//! Executes platform operations on the helper's desktop thread.
//!
//! Authentication, media scheduling and feature channels remain in kd-core.

use std::{collections::HashMap, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use kd_core::internal::{
    kd_capture as capture,
    kd_codec::VideoEncoder,
    kd_input::{self as input, InputInjector},
    kd_session::runtime::HostResources,
};

use kd_assist::{audio::AudioBackend, system::SystemBackend};

use crate::protocol::{self, Command, Input, Packet, Request, Response};

struct Resources {
    platform: HostResources,
    frames: Option<capture::FrameReceiver>,
    displays: HashMap<u64, (Box<dyn capture::Capturer>, capture::FrameReceiver)>,
    encoders: HashMap<u64, Box<dyn VideoEncoder>>,
}

impl Drop for Resources {
    fn drop(&mut self) {
        let _ = self.platform.input.release_all();
        let _ = self.platform.capturer.stop();
    }
}

async fn read_frame(
    frames: &mut capture::FrameReceiver,
    wait: Duration,
) -> Result<Packet<Response>> {
    match tokio::time::timeout(wait, frames.recv()).await {
        Ok(Some(frame)) => {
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
        Ok(None) => match frames.terminal_error() {
            Some(error) => Err(error.into()),
            None => bail!("capture stream ended"),
        },
        Err(_) => Ok(Packet::new(Response::Frame(None))),
    }
}

/// Owns platform resources, without creating a network or authentication runtime.
pub struct Desktop {
    #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
    agents: HashMap<u64, kd_core::agent::DesktopAgent>,
    factory: fn() -> kd_core::Result<HostResources>,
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
    pub fn new(factory: fn() -> kd_core::Result<HostResources>) -> Self {
        Self {
            #[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
            agents: HashMap::new(),
            factory,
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
                    let factory = self.factory;
                    self.agents.insert(
                        slot,
                        kd_core::agent::DesktopAgent::new(std::rc::Rc::new(factory)),
                    );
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
            let mut failure = None;
            for resource in self.slots.values_mut() {
                if let Err(error) = resource.platform.input.release_all() {
                    failure = Some(error);
                }
            }
            if let Some(error) = failure {
                return Err(error.into());
            }
            return Ok(Packet::new(Response::Ok));
        }
        let describe = matches!(command, Command::OpenWithCapabilities);
        if describe || matches!(command, Command::Open) {
            ensure!(
                !self.slots.contains_key(&slot),
                "duplicate desktop resource identifier"
            );
            ensure!(self.slots.len() < 16, "desktop resource limit reached");
            let platform = (self.factory)()?;
            let independent_capture =
                describe && platform.capturer.independent_display_capturer().is_some();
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
                resource.frames = Some(platform.capturer.start(
                    &display.id,
                    capture::CaptureOptions {
                        target_fps: fps,
                        ..Default::default()
                    },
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
                return read_frame(frames, Duration::from_millis(40)).await;
            }
            Command::StartDisplay { id, display, fps } => {
                resource.displays.remove(&id);
                ensure!(resource.displays.len() < 4, "display capture limit reached");
                let mut capture = platform
                    .capturer
                    .independent_display_capturer()
                    .context("independent display capture unavailable")?;
                let frames = capture.start(
                    &display,
                    capture::CaptureOptions {
                        target_fps: fps,
                        ..Default::default()
                    },
                )?;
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
                return read_frame(frames, Duration::ZERO).await;
            }
            Command::Cursor => {
                let state = platform.cursor.poll()?;
                let shape = state.shape;
                response.message = Response::Cursor(protocol::Cursor {
                    id: shape.id,
                    width: shape.width,
                    height: shape.height,
                    hotspot: [shape.hotspot.x, shape.hotspot.y],
                    pixels: [state.position_pixels.x, state.position_pixels.y],
                    points: [state.position_points.x, state.position_points.y],
                    display: state.display_id,
                    visible: state.visible,
                    xor: shape.xor_mask.is_some(),
                });
                response.blob = shape.rgba.to_vec();
                if let Some(mask) = shape.xor_mask {
                    response.blob.extend_from_slice(&mask);
                }
            }
            Command::Input(event) => inject(&mut *platform.input, event)?,
            Command::RebuildInput(displays) => {
                platform.input.release_all()?;
                platform.input =
                    (platform.rebuild_input)(displays.into_iter().map(Into::into).collect())?;
            }
            Command::CreateEncoder { id, codec, config } => {
                ensure!(
                    resource.encoders.len() < 4 || resource.encoders.contains_key(&id),
                    "encoder resource limit reached"
                );
                resource
                    .encoders
                    .insert(id, platform.encoders.create(codec.into(), config.into())?);
            }
            Command::DropEncoder { id } => {
                resource.encoders.remove(&id);
            }
            Command::Encode { id, frame, force } => {
                let encoder = resource.encoders.get_mut(&id).context("unknown encoder")?;
                let frame = frame.unpack(&packet.blob)?;
                let packets = encoder.encode(&frame, force)?;
                let mut metadata = Vec::with_capacity(packets.len());
                for packet in packets {
                    ensure!(
                        packet.data.len() <= protocol::MAX_BLOB.saturating_sub(response.blob.len()),
                        "encoded frame too large"
                    );
                    metadata.push(protocol::Encoded {
                        length: packet.data.len(),
                        keyframe: packet.keyframe,
                        pts: packet.pts,
                    });
                    response.blob.extend_from_slice(&packet.data);
                }
                response.message = Response::Encoded(metadata);
            }
            Command::Bitrate { id, value } => resource
                .encoders
                .get_mut(&id)
                .context("unknown encoder")?
                .set_bitrate(value)?,
            Command::Framerate { id, value } => resource
                .encoders
                .get_mut(&id)
                .context("unknown encoder")?
                .set_framerate(value)?,
            Command::Keyframe { id } => resource
                .encoders
                .get_mut(&id)
                .context("unknown encoder")?
                .request_keyframe(),
        }
        Ok(response)
    }
}

fn inject(injector: &mut dyn InputInjector, event: Input) -> Result<()> {
    match event {
        Input::Move { display, x, y } => injector.mouse_move(display, x, y)?,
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

/// Serves commands until the parent closes its pipe. Dropping releases every input.
pub async fn serve(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    factory: fn() -> kd_core::Result<HostResources>,
) -> Result<()> {
    serve_inner(stream, factory, false, None).await
}

/// Attaches desktop operations to the current input desktop in the native helper.
#[cfg(windows)]
pub async fn serve_native(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
) -> Result<()> {
    let logs = crate::diagnostics::init_helper()?;
    serve_inner(
        stream,
        crate::windows::capture::native_resources,
        true,
        Some(&logs),
    )
    .await
}

async fn serve_inner(
    stream: &mut (impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin),
    factory: fn() -> kd_core::Result<HostResources>,
    _native: bool,
    logs: Option<&std::sync::mpsc::Receiver<String>>,
) -> Result<()> {
    let mut desktop = Desktop::new(factory);
    loop {
        let packet: Packet<Request> = match protocol::read(stream).await {
            Ok(packet) => packet,
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::UnexpectedEof | std::io::ErrorKind::BrokenPipe
                ) =>
            {
                return Ok(());
            }
            Err(error) => return Err(error.into()),
        };
        #[cfg(windows)]
        let _desktop = if _native
            && matches!(
                packet.message.command,
                Command::ReleaseAll
                    | Command::Open
                    | Command::OpenWithCapabilities
                    | Command::Displays
                    | Command::Cursor
                    | Command::Input(_)
                    | Command::RebuildInput(_)
            ) {
            match input::switch_to_input_desktop() {
                Ok(guard) => Some(guard),
                Err(error) => {
                    protocol::write(stream, &Packet::new(Response::Error(error.to_string())))
                        .await?;
                    continue;
                }
            }
        } else {
            None
        };
        let response = desktop.execute(packet).await;
        if let Some(logs) = logs {
            for message in logs.try_iter().take(protocol::MAX_HELPER_DIAGNOSTICS) {
                protocol::write(stream, &Packet::new(Response::Diagnostic(message))).await?;
            }
        }
        protocol::write(stream, &response).await?;
    }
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
