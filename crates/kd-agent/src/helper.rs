//! Executes platform operations on the helper's desktop thread.
//!
//! Authentication, media scheduling and feature channels remain in kd-core.

use std::{
    collections::HashMap,
    future::Future,
    pin::pin,
    task::{Context as TaskContext, Poll, Waker},
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail, ensure};
use kd_core::internal::{
    kd_capture as capture,
    kd_codec::{EncodedPacket, VideoEncoder},
    kd_input::{self as input, InputInjector},
    kd_session::runtime::{
        EncoderFactory, HostResources, InputRebuilder, RegistryEncoderFactory, encode_capture_frame,
    },
};

use kd_assist::{audio::AudioBackend, system::SystemBackend};

use crate::protocol::{self, Command, Input, Packet, Request, Response};

const MAX_DESKTOP_SLOTS: usize = 16;

struct Resources {
    platform: HostResources,
    frames: Option<CaptureStream>,
    displays: HashMap<u64, (Box<dyn capture::Capturer>, CaptureStream)>,
    encoders: HashMap<u64, Encoder>,
}

struct Encoder {
    video: Box<dyn VideoEncoder>,
    accepts_native: bool,
    force: bool,
}

struct RetainedFrame {
    token: u64,
    frame: capture::CaptureFrame,
    ready_at: Option<Instant>,
}

struct CaptureStream {
    frames: capture::FrameReceiver,
    fps: u32,
    latest: Option<RetainedFrame>,
}

impl CaptureStream {
    fn start(capturer: &mut dyn capture::Capturer, display: &str, fps: u32) -> Result<Self> {
        let frames = capturer.start(
            display,
            capture::CaptureOptions {
                target_fps: fps,
                ..Default::default()
            },
        )?;
        Ok(Self {
            frames,
            fps,
            latest: None,
        })
    }

    async fn pixels(&mut self, wait: Duration) -> Result<Packet<Response>> {
        if self.latest.is_some() {
            // A snapshot asks for CPU pixels only for the lifetime of this request.
            let mut snapshot = self.frames.subscribe();
            read_frame(&mut snapshot, Duration::from_millis(40)).await
        } else {
            read_frame(&mut self.frames, wait).await
        }
    }

    async fn describe(
        &mut self,
        token: u64,
        measured: bool,
        accepts_native: bool,
    ) -> Result<Packet<Response>> {
        self.frames.set_demand(capture::FrameDemand {
            target_fps: self.fps,
            accepts_native,
        });
        self.frames.set_timing_enabled(measured);
        let Some(frame) = next_frame(&mut self.frames, Duration::ZERO).await? else {
            return Ok(Packet::new(Response::FrameInfo(None)));
        };
        let (ready_at, overwritten, dxgi) = if measured {
            let (at, overwritten, stages) = self
                .frames
                .take_timing_with_stages(frame.timestamp)
                .unwrap_or((frame.timestamp, 0, None));
            (Some(at), overwritten, stages)
        } else {
            (None, 0, None)
        };
        let info = protocol::FrameInfo {
            width: frame.width,
            height: frame.height,
            age_us: micros(frame.timestamp.elapsed()),
            timing: ready_at.map(|at| protocol::CaptureTiming {
                ready_after_us: micros(at.saturating_duration_since(frame.timestamp)),
                overwritten,
                dxgi: dxgi.map(|stages| {
                    [
                        stages.acquire_wait_us,
                        stages.staging_copy_us,
                        stages.map_us,
                        stages.cpu_and_pointer_us,
                    ]
                }),
            }),
        };
        self.latest = Some(RetainedFrame {
            token,
            frame,
            ready_at,
        });
        Ok(Packet::new(Response::FrameInfo(Some(info))))
    }
}

fn stream<'a>(
    primary: &'a mut Option<CaptureStream>,
    displays: &'a mut HashMap<u64, (Box<dyn capture::Capturer>, CaptureStream)>,
    id: Option<u64>,
) -> Result<&'a mut CaptureStream> {
    match id {
        Some(id) => displays.get_mut(&id).map(|(_, stream)| stream),
        None => primary.as_mut(),
    }
    .context("capture has not started")
}

impl Drop for Resources {
    fn drop(&mut self) {
        let _ = self.platform.input.release_all();
        let _ = self.platform.capturer.stop();
    }
}

async fn next_frame(
    frames: &mut capture::FrameReceiver,
    wait: Duration,
) -> Result<Option<capture::CaptureFrame>> {
    let result = if wait.is_zero() {
        // The broker serializes requests from every display.
        // A quiet capture should return immediately without arming a timer.
        match pin!(frames.recv()).poll(&mut TaskContext::from_waker(Waker::noop())) {
            Poll::Ready(frame) => Some(frame),
            Poll::Pending => None,
        }
    } else {
        tokio::time::timeout(wait, frames.recv()).await.ok()
    };
    match result {
        Some(Some(frame)) => Ok(Some(frame)),
        Some(None) => match frames.terminal_error() {
            Some(error) => Err(error.into()),
            None => bail!("capture stream ended"),
        },
        None => Ok(None),
    }
}

async fn read_frame(
    frames: &mut capture::FrameReceiver,
    wait: Duration,
) -> Result<Packet<Response>> {
    match next_frame(frames, wait).await? {
        Some(frame) => {
            frame.validate()?;
            Ok(Packet {
                message: Response::Frame(Some(protocol::Frame {
                    width: frame.width,
                    height: frame.height,
                    stride: frame.stride,
                    format: frame.format.into(),
                })),
                blob: frame.data.to_vec(),
            })
        }
        None => Ok(Packet::new(Response::Frame(None))),
    }
}

fn micros(duration: Duration) -> u64 {
    duration.as_micros() as u64
}

fn pack_video(packets: Vec<EncodedPacket>) -> Result<(Vec<protocol::Encoded>, Vec<u8>)> {
    let mut metadata = Vec::with_capacity(packets.len());
    let mut blob = Vec::new();
    for packet in packets {
        ensure!(
            packet.data.len() <= protocol::MAX_BLOB.saturating_sub(blob.len()),
            "encoded frame too large"
        );
        metadata.push(protocol::Encoded {
            length: packet.data.len(),
            keyframe: packet.keyframe,
            pts: packet.pts,
        });
        blob.extend_from_slice(&packet.data);
    }
    Ok((metadata, blob))
}

/// Owns platform resources, without creating a network or authentication runtime.
pub struct Desktop {
    #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
    agents: HashMap<u64, kd_core::agent::DesktopAgent>,
    factory: kd_core::ResourceFactory,
    slots: HashMap<u64, Resources>,
    privacy: HashMap<u64, Box<dyn kd_assist::system::PrivacyGuard>>,
    audio: HashMap<u64, kd_assist::audio::Capture>,
    #[cfg(windows)]
    annotation: Option<std::sync::Arc<dyn kd_assist::annotation::Overlay>>,
    #[cfg(windows)]
    local_activity: Option<PhysicalActivity>,
}

#[cfg(windows)]
struct PhysicalActivity {
    clock: tokio::sync::watch::Receiver<Option<tokio::time::Instant>>,
    last: Option<tokio::time::Instant>,
    event_id: u64,
}

#[cfg(windows)]
impl PhysicalActivity {
    fn new() -> Self {
        Self {
            clock: kd_core::windows_local_input_activity(),
            last: None,
            event_id: 0,
        }
    }

    fn sample(&mut self) -> Option<(u64, u64)> {
        let at = (*self.clock.borrow())?;
        if self.last != Some(at) {
            self.last = Some(at);
            self.event_id = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos() as u64;
        }
        Some((self.event_id, at.elapsed().as_millis() as u64))
    }
}

impl Desktop {
    /// Selects the same resource factory used by the shared host pipeline.
    pub fn new(factory: impl Fn() -> kd_core::Result<HostResources> + 'static) -> Self {
        Self {
            #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
            agents: HashMap::new(),
            factory: std::rc::Rc::new(factory),
            slots: HashMap::new(),
            privacy: HashMap::new(),
            audio: HashMap::new(),
            #[cfg(windows)]
            annotation: None,
            #[cfg(windows)]
            local_activity: None,
        }
    }

    /// Executes one ordered command and returns a typed response or diagnostic.
    pub async fn execute(&mut self, packet: Packet<Request>) -> Packet<Response> {
        match self.operation(packet).await {
            Ok(response) => response,
            Err(error) => Packet::new(Response::Error(format!("{error:#}"))),
        }
    }

    async fn operation(&mut self, packet: Packet<Request>) -> Result<Packet<Response>> {
        let Request { slot, command } = packet.message;
        match command {
            Command::EncoderCodecs => {
                return Ok(Packet::new(Response::Codecs(
                    RegistryEncoderFactory
                        .available()
                        .iter()
                        .copied()
                        .map(Into::into)
                        .collect(),
                )));
            }
            #[cfg(windows)]
            Command::Annotation(update) => {
                use kd_assist::annotation::{Update, native_overlay};
                if self.annotation.is_none() && matches!(&update, Update::Start { .. }) {
                    self.annotation = Some(native_overlay()?);
                }
                if let Some(overlay) = &self.annotation {
                    overlay.apply(update)?;
                }
                return Ok(Packet::new(Response::Ok));
            }
            #[cfg(windows)]
            Command::HardwareActivity => {
                let activity = self
                    .local_activity
                    .get_or_insert_with(PhysicalActivity::new);
                return Ok(Packet::new(Response::HardwareActivity(activity.sample())));
            }
            Command::Power { action } => {
                let action = match action {
                    1 => kd_assist::system::PowerAction::Lock,
                    2 => kd_assist::system::PowerAction::Logout,
                    _ => bail!("invalid interactive power action"),
                };
                kd_assist::system::NativeSystem.power(action)?;
                return Ok(Packet::new(Response::Ok));
            }
            Command::Privacy {
                enabled,
                block_input,
            } => {
                self.privacy.remove(&slot);
                if enabled {
                    self.privacy
                        .insert(slot, kd_assist::system::NativeSystem.privacy(block_input)?);
                }
                return Ok(Packet::new(Response::Ok));
            }
            Command::AudioStart => {
                ensure!(self.audio.len() < 16, "audio resource limit");
                self.audio
                    .insert(slot, kd_assist::audio::NativeAudio.capture()?);
                return Ok(Packet::new(Response::Ok));
            }
            Command::AudioStop => {
                self.audio.remove(&slot);
                return Ok(Packet::new(Response::Ok));
            }
            Command::AudioRead => {
                let audio = self.audio.get_mut(&slot).context("audio has not started")?;
                let samples =
                    tokio::time::timeout(Duration::from_millis(25), audio.frames.recv()).await;
                let mut response = Packet::new(Response::Audio);
                if let Ok(samples) = samples {
                    let samples = samples.context("audio source ended")?;
                    response.blob = samples.into_iter().flat_map(f32::to_le_bytes).collect();
                }
                return Ok(response);
            }
            _ => {}
        }
        #[cfg(windows)]
        if let Command::AgentExec {
            options,
            allow_no_user,
        } = &command
        {
            let result =
                crate::windows::exec::execute_in_session(options.clone(), *allow_no_user).await?;
            return Ok(Packet {
                message: Response::Agent {
                    status: kd_core::AgentStatus::Ok as i32,
                    error: String::new(),
                },
                blob: serde_json::to_vec(&result)?,
            });
        }
        #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
        {
            use kd_core::AgentBackend;
            match &command {
                Command::AgentOpen => {
                    ensure!(self.agents.len() < 16, "agent resource limit reached");
                    let factory = self.factory.clone();
                    self.agents
                        .insert(slot, kd_core::agent::DesktopAgent::new(factory));
                    return Ok(Packet::new(Response::Ok));
                }
                Command::AgentClose => {
                    self.agents.remove(&slot);
                    return Ok(Packet::new(Response::Ok));
                }
                Command::Agent { method, params } => {
                    let backend = self
                        .agents
                        .get_mut(&slot)
                        .context("agent helper replaced; reconnect the agent session")?;
                    let reply = match method.as_str() {
                        "__paused" => {
                            let paused = backend.paused();
                            kd_core::AgentReply::ok(
                                serde_json::json!({"paused":paused,"activity_generation":backend.activity_generation()}),
                            )
                        }
                        "__resume" => {
                            kd_core::AgentReply::ok(serde_json::json!({"resumed":backend.resume()}))
                        }
                        "exec" => kd_core::AgentReply::error(
                            kd_core::AgentStatus::Denied,
                            "SYSTEM desktop helper cannot execute commands",
                        ),
                        _ => backend.call(method, params.clone()).await,
                    };
                    return Ok(Packet {
                        message: Response::Agent {
                            status: reply.status as i32,
                            error: reply.error,
                        },
                        blob: serde_json::to_vec(&reply.result)?,
                    });
                }
                _ => {}
            }
        }
        if matches!(command, Command::ReleaseAll) {
            self.privacy.clear();
            self.audio.clear();
            release_inputs(
                self.slots
                    .values_mut()
                    .map(|resource| &mut resource.platform.input),
            )?;
            return Ok(Packet::new(Response::Ok));
        }
        let describe = matches!(command, Command::OpenWithCapabilities);
        if describe || matches!(command, Command::Open) {
            ensure!(
                !self.slots.contains_key(&slot),
                "duplicate desktop resource identifier"
            );
            ensure!(
                self.slots.len() < MAX_DESKTOP_SLOTS,
                "desktop resource limit reached"
            );
            let platform = (self.factory)()?;
            let independent_capture =
                describe && platform.capturer.independent_display_capturer().is_some();
            let relative_mouse = platform.input.supports_relative_mouse();
            let codecs = platform
                .encoders
                .available()
                .iter()
                .copied()
                .map(Into::into)
                .collect();
            self.slots.insert(
                slot,
                Resources {
                    platform,
                    frames: None,
                    displays: HashMap::new(),
                    encoders: HashMap::new(),
                },
            );
            let response = if describe {
                Response::Opened {
                    codecs,
                    independent_capture,
                    relative_mouse,
                }
            } else {
                Response::Codecs(codecs)
            };
            return Ok(Packet::new(response));
        }
        if matches!(command, Command::Close) {
            self.slots.remove(&slot);
            return Ok(Packet::new(Response::Ok));
        }
        let resource = self
            .slots
            .get_mut(&slot)
            .context("unknown desktop resource identifier")?;
        let platform = &mut resource.platform;
        let mut response = Packet::new(Response::Ok);
        match command {
            #[cfg(windows)]
            Command::Annotation(_) => unreachable!(),
            Command::ReleaseAll
            | Command::Open
            | Command::OpenWithCapabilities
            | Command::EncoderCodecs
            | Command::Close
            | Command::Power { .. }
            | Command::Privacy { .. }
            | Command::AudioStart
            | Command::AudioRead
            | Command::AudioStop => unreachable!(),
            Command::AgentExec { .. } => {
                anyhow::bail!("session execution is available only on Windows")
            }
            Command::AgentOpen | Command::AgentClose | Command::Agent { .. } => unreachable!(),
            #[cfg(windows)]
            Command::HardwareActivity => unreachable!("handled before opening slot"),
            #[cfg(any(windows, test))]
            Command::Kvm(_) => bail!("input sharing requires the service input pipe"),
            Command::Displays => {
                response.message = Response::Displays(
                    platform
                        .capturer
                        .displays()?
                        .into_iter()
                        .map(Into::into)
                        .collect(),
                )
            }
            Command::Start { display, fps } => {
                resource.frames = None;
                // Console transitions can temporarily replace the monitor identifier.
                // The normal host inventory refresh reconciles the new geometry.
                let displays = platform.capturer.displays()?;
                let display = displays
                    .iter()
                    .find(|d| d.id == display)
                    .or_else(|| displays.iter().find(|d| d.is_primary))
                    .or(displays.first())
                    .context("no active display")?;
                resource.frames = Some(CaptureStream::start(
                    &mut *platform.capturer,
                    &display.id,
                    fps,
                )?);
            }
            Command::Stop => {
                resource.frames = None;
                platform.capturer.stop()?;
            }
            Command::Frame => {
                let frames = resource
                    .frames
                    .as_mut()
                    .context("capture has not started")?;
                return frames.pixels(Duration::from_millis(40)).await;
            }
            Command::StartDisplay { id, display, fps } => {
                resource.displays.remove(&id);
                ensure!(resource.displays.len() < 4, "display capture limit reached");
                let mut capture = platform
                    .capturer
                    .independent_display_capturer()
                    .context("independent display capture unavailable")?;
                let frames = CaptureStream::start(&mut *capture, &display, fps)?;
                resource.displays.insert(id, (capture, frames));
            }
            Command::StopDisplay { id } => {
                resource.displays.remove(&id);
            }
            Command::DisplayFrame { id } => {
                let (_, frames) = resource
                    .displays
                    .get_mut(&id)
                    .context("capture has not started")?;
                // A quiet display must not hold the shared helper pipe while others have frames.
                return frames.pixels(Duration::ZERO).await;
            }
            Command::FrameInfo {
                capture,
                token,
                encoder,
                measured,
            } => {
                ensure!(
                    packet.blob.is_empty(),
                    "unexpected frame information payload"
                );
                let accepts_native = resource
                    .encoders
                    .get(&encoder)
                    .is_some_and(|encoder| encoder.accepts_native);
                let stream = stream(&mut resource.frames, &mut resource.displays, capture)?;
                return stream.describe(token, measured, accepts_native).await;
            }
            Command::Cursor => {
                let state = platform
                    .cursor
                    .latest()
                    .context("cursor is not available yet")?;
                let shape = &state.shape;
                response.message = Response::Cursor(protocol::Cursor {
                    id: shape.id,
                    width: shape.width,
                    height: shape.height,
                    hotspot: [shape.hotspot.x, shape.hotspot.y],
                    pixels: [state.position_pixels.x, state.position_pixels.y],
                    points: [state.position_points.x, state.position_points.y],
                    display: state.display_id.clone(),
                    visible: state.visible,
                    xor: shape.xor_mask.is_some(),
                });
                response.blob = shape.rgba.to_vec();
                if let Some(mask) = &shape.xor_mask {
                    response.blob.extend_from_slice(mask);
                }
            }
            Command::Input(event) => inject(&mut *platform.input, event)?,
            Command::RebuildInput(displays) => {
                rebuild_input(&mut platform.input, &mut platform.rebuild_input, displays)?;
            }
            Command::CreateEncoder { id, codec, config } => {
                ensure!(
                    resource.encoders.len() < 4 || resource.encoders.contains_key(&id),
                    "encoder resource limit reached"
                );
                let video = platform.encoders.create(codec.into(), config.into())?;
                resource.encoders.insert(
                    id,
                    Encoder {
                        accepts_native: video.supports_native_frames(),
                        video,
                        force: true,
                    },
                );
            }
            Command::DropEncoder { id } => {
                resource.encoders.remove(&id);
            }
            Command::Encode { id, frame, force } => {
                let encoder = resource.encoders.get_mut(&id).context("unknown encoder")?;
                let frame = frame.unpack(&packet.blob)?;
                let packets = encoder.video.encode(&frame, force || encoder.force)?;
                encoder.force = false;
                let (metadata, blob) = pack_video(packets)?;
                response.blob = blob;
                response.message = Response::Encoded(metadata);
            }
            Command::EncodeDisplay {
                id,
                capture,
                token,
                pts,
                force,
                measured,
            } => {
                ensure!(packet.blob.is_empty(), "unexpected desktop encode payload");
                let encoder = resource.encoders.get_mut(&id).context("unknown encoder")?;
                let stream = stream(&mut resource.frames, &mut resource.displays, capture)?;
                let Some(retained) = stream.latest.as_ref().filter(|frame| frame.token == token)
                else {
                    // Capture may have restarted since the descriptor was received.
                    return Ok(Packet::new(Response::EncodedDisplay {
                        packets: Vec::new(),
                        timing: protocol::EncodeTiming::default(),
                    }));
                };
                let started = Instant::now();
                let had_native = encoder.accepts_native;
                if force || encoder.force {
                    encoder.video.request_keyframe();
                }
                let result = encode_capture_frame(
                    &mut *encoder.video,
                    &retained.frame,
                    pts,
                    force || encoder.force,
                    measured,
                    &mut encoder.accepts_native,
                );
                let elapsed_us = micros(started.elapsed());
                if had_native && !encoder.accepts_native {
                    tracing::warn!("encoder rejected native input; using CPU capture frames");
                    stream.frames.set_demand(capture::FrameDemand {
                        target_fps: stream.fps,
                        accepts_native: false,
                    });
                }
                encoder.force = retained.frame.is_native_only() && !encoder.accepts_native;
                let (packets, stages) = result?;
                let timing = protocol::EncodeTiming {
                    elapsed_us,
                    capture_to_encode_us: retained
                        .ready_at
                        .map(|ready| micros(started.saturating_duration_since(ready))),
                    stages: stages.map(|stages| {
                        [
                            micros(stages.color_conversion),
                            micros(stages.input_sample),
                            micros(stages.codec_processing),
                        ]
                    }),
                };
                let (packets, blob) = pack_video(packets)?;
                return Ok(Packet {
                    message: Response::EncodedDisplay { packets, timing },
                    blob,
                });
            }
            Command::Bitrate { id, value } => resource
                .encoders
                .get_mut(&id)
                .context("unknown encoder")?
                .video
                .set_bitrate(value)?,
            Command::Framerate { id, value } => resource
                .encoders
                .get_mut(&id)
                .context("unknown encoder")?
                .video
                .set_framerate(value)?,
            Command::Keyframe { id } => {
                resource
                    .encoders
                    .get_mut(&id)
                    .context("unknown encoder")?
                    .force = true
            }
        }
        Ok(response)
    }
}

pub(crate) fn inject(injector: &mut dyn InputInjector, event: Input) -> Result<()> {
    match event {
        Input::Move { display, x, y } => injector.mouse_move(display, x, y)?,
        Input::RelativeMove { display, dx, dy } => injector.mouse_move_relative(display, dx, dy)?,
        Input::Button { button, down } => injector.mouse_button(
            match button {
                0 => input::MouseButton::Left,
                1 => input::MouseButton::Middle,
                2 => input::MouseButton::Right,
                3 => input::MouseButton::Back,
                4 => input::MouseButton::Forward,
                _ => bail!("invalid mouse button"),
            },
            down,
        )?,
        Input::Wheel { dx, dy, pixels } => injector.mouse_wheel(
            dx,
            dy,
            if pixels {
                input::ScrollUnit::Pixel
            } else {
                input::ScrollUnit::Line
            },
        )?,
        Input::Key { hid, down } => injector.key(input::HidUsage(hid), down)?,
        Input::Character { value, down } => injector.key_char(value, down)?,
        Input::Text(text) => {
            ensure!(text.len() <= 32_768, "text input too large");
            injector.text(&text)?;
        }
        Input::Release => injector.release_all()?,
    }
    Ok(())
}

fn rebuild_input(
    injector: &mut Box<dyn InputInjector>,
    rebuild: &mut InputRebuilder,
    displays: Vec<protocol::Geometry>,
) -> Result<()> {
    injector.release_all()?;
    *injector = rebuild(displays.into_iter().map(Into::into).collect())?;
    Ok(())
}

fn release_inputs<'a>(
    injectors: impl Iterator<Item = &'a mut Box<dyn InputInjector>>,
) -> input::Result<()> {
    let mut result = Ok(());
    for injector in injectors {
        if let Err(error) = injector.release_all() {
            result = Err(error);
        }
    }
    result
}

#[cfg(any(windows, test))]
struct InputSlot {
    injector: Box<dyn InputInjector>,
    rebuild: InputRebuilder,
}

#[cfg(any(windows, test))]
impl Drop for InputSlot {
    fn drop(&mut self) {
        if let Err(error) = self.injector.release_all() {
            tracing::debug!(%error, "could not release input on desktop helper cleanup");
        }
    }
}

#[cfg(any(windows, test))]
fn input_operation(
    slots: &mut HashMap<u64, InputSlot>,
    factory: &impl Fn() -> kd_core::Result<HostResources>,
    packet: Packet<Request>,
) -> Result<Response> {
    ensure!(packet.blob.is_empty(), "unexpected input payload");
    let Request { slot, command } = packet.message;
    match command {
        Command::Open => {
            ensure!(
                !slots.contains_key(&slot),
                "duplicate desktop resource identifier"
            );
            ensure!(
                slots.len() < MAX_DESKTOP_SLOTS,
                "desktop resource limit reached"
            );
            // Construct the thread-bound injector here using the native display layout.
            let HostResources {
                input,
                rebuild_input,
                ..
            } = factory()?;
            let relative_mouse = input.supports_relative_mouse();
            slots.insert(
                slot,
                InputSlot {
                    injector: input,
                    rebuild: rebuild_input,
                },
            );
            Ok(Response::InputOpened { relative_mouse })
        }
        Command::Close => {
            slots.remove(&slot);
            Ok(Response::Ok)
        }
        Command::ReleaseAll => {
            release_inputs(slots.values_mut().map(|slot| &mut slot.injector))?;
            Ok(Response::Ok)
        }
        Command::Input(event) => {
            let slot = slots
                .get_mut(&slot)
                .context("unknown desktop resource identifier")?;
            inject(&mut *slot.injector, event)?;
            Ok(Response::Ok)
        }
        Command::RebuildInput(displays) => {
            let slot = slots
                .get_mut(&slot)
                .context("unknown desktop resource identifier")?;
            rebuild_input(&mut slot.injector, &mut slot.rebuild, displays)?;
            Ok(Response::Ok)
        }
        _ => bail!("command does not belong on the input pipe"),
    }
}

#[cfg(any(windows, test))]
pub(crate) async fn serve_input(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    factory: impl Fn() -> kd_core::Result<HostResources>,
    _native: bool,
    mut kvm: Option<crate::kvm_capture::Desktop>,
) -> Result<()> {
    let mut slots = HashMap::new();
    loop {
        let request = read_request(stream);
        let packet = match &mut kvm {
            Some(kvm) => kvm.read(request).await?,
            None => request.await?,
        };
        let Some(packet) = packet else { break };
        if packet.message.slot == protocol::KVM_SLOT {
            let response = kvm
                .as_mut()
                .context("service input sharing is unavailable")
                .and_then(|kvm| kvm.call(packet))
                .unwrap_or_else(|error| Response::Error(format!("{error:#}")));
            protocol::write(stream, &Packet::new(response)).await?;
            continue;
        }
        if matches!(packet.message.command, Command::ReleaseAll) {
            kvm.take();
        }
        #[cfg(windows)]
        let _desktop = match enter_desktop(_native, &packet.message.command) {
            Ok(guard) => guard,
            Err(error) => {
                protocol::write(stream, &Packet::new(Response::Error(error.to_string()))).await?;
                continue;
            }
        };
        let response = input_operation(&mut slots, &factory, packet)
            .unwrap_or_else(|error| Response::Error(format!("{error:#}")));
        protocol::write(stream, &Packet::new(response)).await?;
    }
    Ok(())
}

/// Serves commands until the parent closes its pipe. Dropping releases every input.
pub async fn serve(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    factory: impl Fn() -> kd_core::Result<HostResources> + 'static,
) -> Result<()> {
    serve_inner(stream, factory, false, false, None).await
}

/// Attaches desktop operations to the current input desktop in the native helper.
#[cfg(windows)]
pub async fn serve_native(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    pattern: Option<(u32, u32)>,
    input_pipe: Option<(String, u32)>,
    data_dir: Option<&std::path::Path>,
) -> Result<()> {
    let logs = crate::diagnostics::init_helper(data_dir)?;
    if pattern.is_none() {
        kd_core::internal::kd_capture::windows::virtual_display::start_console_worker();
    }
    let factory = move || match pattern {
        Some((width, height)) => kd_core::internal::sized_pattern_resources(width, height),
        None => crate::windows::capture::native_resources(),
    };
    let worker = if let Some((name, parent)) = input_pipe {
        let system = pattern.is_none() && crate::windows::process::Token::current()?.is_system()?;
        let (stop, stopped) = tokio::sync::oneshot::channel();
        let worker = std::thread::Builder::new()
            .name("desktop.input".into())
            .spawn(move || {
                let run = || -> Result<()> {
                    let runtime = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()?;
                    runtime.block_on(async {
                        tokio::select! {
                            result = async {
                                let mut stream = crate::windows::pipe::connect(&name, parent).await?;
                                let kvm = system.then(crate::kvm_capture::Desktop::native);
                                serve_input(&mut stream, factory, true, kvm).await
                            } => result,
                            _ = stopped => Ok(()),
                        }
                    })
                };
                if let Err(error) = run() {
                    tracing::warn!(%error, "desktop input worker stopped");
                }
            })?;
        Some((stop, worker))
    } else {
        None
    };
    let result = serve_inner(stream, factory, true, worker.is_some(), Some(&logs)).await;
    if let Some((stop, worker)) = worker {
        let _ = stop.send(());
        worker
            .join()
            .map_err(|_| anyhow::anyhow!("desktop input worker panicked"))?;
    }
    result
}

#[cfg(windows)]
fn enter_desktop(
    native: bool,
    command: &Command,
) -> input::Result<Option<input::InputDesktopGuard>> {
    (native
        && (command.is_desktop_input()
            || matches!(
                command,
                Command::ReleaseAll
                    | Command::Open
                    | Command::OpenWithCapabilities
                    | Command::Displays
            )))
    .then(input::switch_to_input_desktop)
    .transpose()
}

async fn read_request(
    stream: &mut (impl tokio::io::AsyncRead + Unpin),
) -> Result<Option<Packet<Request>>> {
    match protocol::read(stream).await {
        Ok(packet) => Ok(Some(packet)),
        Err(error)
            if matches!(
                error.kind(),
                std::io::ErrorKind::UnexpectedEof | std::io::ErrorKind::BrokenPipe
            ) =>
        {
            Ok(None)
        }
        Err(error) => Err(error.into()),
    }
}

pub(crate) async fn serve_inner(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    factory: impl Fn() -> kd_core::Result<HostResources> + 'static,
    _native: bool,
    separate_input: bool,
    logs: Option<&std::sync::mpsc::Receiver<String>>,
) -> Result<()> {
    let mut desktop = Desktop::new(factory);
    while let Some(packet) = read_request(stream).await? {
        #[cfg(any(windows, test))]
        if packet.message.slot == protocol::KVM_SLOT {
            let response = Packet::new(Response::Error(
                "input sharing requires the service input pipe".into(),
            ));
            protocol::write(stream, &response).await?;
            continue;
        }
        if separate_input && packet.message.command.is_desktop_input() {
            let response = Packet::new(Response::Error("input requires the input pipe".into()));
            protocol::write(stream, &response).await?;
            continue;
        }
        #[cfg(windows)]
        let _desktop = match enter_desktop(_native, &packet.message.command) {
            Ok(guard) => guard,
            Err(error) => {
                protocol::write(stream, &Packet::new(Response::Error(error.to_string()))).await?;
                continue;
            }
        };
        let response = desktop.execute(packet).await;
        if let Some(logs) = logs {
            for message in logs.try_iter().take(protocol::MAX_HELPER_DIAGNOSTICS) {
                protocol::write(stream, &Packet::new(Response::Diagnostic(message))).await?;
            }
        }
        protocol::write(stream, &response).await?;
    }
    Ok(())
}

/// Holds WGC on a separate native thread in the login-user helper.
#[cfg(windows)]
pub(crate) struct WindowCapture {
    pub(crate) frames: tokio::sync::Mutex<capture::FrameReceiver>,
    _stop: std::sync::mpsc::Sender<()>,
}

#[cfg(windows)]
impl WindowCapture {
    pub(crate) async fn start(target: capture::WindowTarget, fps: u32) -> std::io::Result<Self> {
        let (ready, result) = tokio::sync::oneshot::channel();
        let (stop, stopped) = std::sync::mpsc::channel();
        std::thread::Builder::new()
            .name("user.workspace.capture".into())
            .spawn(move || {
                // WGC pins a process-wide MTA in kd-capture. The thread stays on its
                // inherited Default desktop because attaching an input desktop
                // handle can cause CreateForWindow to return access denied.
                let mut capturer = match capture::default_capturer() {
                    Ok(capturer) => capturer,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                let frames = capturer.start_window(
                    target,
                    capture::CaptureOptions {
                        target_fps: fps,
                        show_cursor: true,
                        ..Default::default()
                    },
                );
                if ready.send(frames).is_ok() {
                    let _ = stopped.recv();
                }
                let _ = capturer.stop();
            })?;
        let frames = result
            .await
            .map_err(std::io::Error::other)?
            .map_err(std::io::Error::other)?;
        Ok(Self {
            frames: tokio::sync::Mutex::new(frames),
            _stop: stop,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    static RELEASES: AtomicUsize = AtomicUsize::new(0);

    #[tokio::test]
    async fn display_capture_demand_tracks_the_helpers_encoder() {
        let (sender, frames) = capture::frame_channel();
        let mut stream = CaptureStream {
            frames,
            fps: 120,
            latest: None,
        };
        let first = stream.describe(1, true, true).await.unwrap();
        assert!(matches!(first.message, Response::FrameInfo(None)));
        assert!(sender.timing_enabled());
        assert_eq!(
            sender.demand(),
            capture::FrameDemand {
                target_fps: 120,
                accepts_native: true,
            }
        );
        stream.describe(2, false, false).await.unwrap();
        assert!(!sender.timing_enabled());
        assert_eq!(
            sender.demand(),
            capture::FrameDemand {
                target_fps: 120,
                accepts_native: false,
            }
        );
    }

    struct Input {
        inner: Box<dyn InputInjector>,
        fail: bool,
    }
    impl InputInjector for Input {
        fn mouse_move(&mut self, d: u64, x: f64, y: f64) -> input::Result<()> {
            self.inner.mouse_move(d, x, y)
        }
        fn mouse_button(&mut self, b: input::MouseButton, down: bool) -> input::Result<()> {
            self.inner.mouse_button(b, down)
        }
        fn mouse_wheel(&mut self, x: f64, y: f64, u: input::ScrollUnit) -> input::Result<()> {
            self.inner.mouse_wheel(x, y, u)
        }
        fn key(&mut self, key: input::HidUsage, down: bool) -> input::Result<()> {
            self.inner.key(key, down)
        }
        fn key_char(&mut self, ch: char, down: bool) -> input::Result<()> {
            self.inner.key_char(ch, down)
        }
        fn text(&mut self, text: &str) -> input::Result<()> {
            self.inner.text(text)
        }
        fn release_all(&mut self) -> input::Result<()> {
            RELEASES.fetch_add(1, Ordering::Relaxed);
            if self.fail {
                Err(input::InputError::Os {
                    operation: "test release",
                    source: std::io::Error::other("release failed"),
                })
            } else {
                self.inner.release_all()
            }
        }
    }
    fn resources() -> kd_core::Result<HostResources> {
        let mut resources = kd_core::pattern_resources()?;
        resources.input = Box::new(Input {
            inner: resources.input,
            fail: true,
        });
        Ok(resources)
    }

    #[tokio::test]
    async fn release_all_attempts_every_slot_even_when_one_injector_fails() {
        RELEASES.store(0, Ordering::Relaxed);
        let mut desktop = Desktop::new(resources);
        for slot in [1, 2, 3] {
            assert!(matches!(
                desktop
                    .execute(Packet::new(Request {
                        slot,
                        command: Command::Open
                    }))
                    .await
                    .message,
                Response::Codecs(_)
            ));
        }
        assert!(matches!(
            desktop
                .execute(Packet::new(Request {
                    slot: 0,
                    command: Command::ReleaseAll
                }))
                .await
                .message,
            Response::Error(_)
        ));
        assert_eq!(RELEASES.load(Ordering::Relaxed), 3);
    }
}
