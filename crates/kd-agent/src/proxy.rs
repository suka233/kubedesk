//! Implements the existing host resource traits through the helper pipe.

use std::{
    io,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use kd_core::internal::{
    kd_capture::{self as capture, Capturer, CursorReader},
    kd_codec::{self as codec, VideoEncoder},
    kd_input::{self as input, InputInjector},
    kd_session::runtime::{
        DesktopCapture, DesktopEncode, DesktopEncoder, DesktopFrame, DesktopVideo, EncoderFactory,
        HostResources,
    },
};

use crate::protocol::{self, Command, Input, Packet, Request, Response};

/// Local requests to one supervised helper, callable by capture and input workers.
pub trait Rpc: Send + Sync {
    /// Sends a request and consumes exactly one response.
    fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>>;
    /// Sends idempotent resource cleanup during adapter destruction.
    fn notify(&self, packet: Packet<Request>);
    /// Runs in the service process after the host runtime authorized input.
    fn secure_attention(&self) -> io::Result<()>;
}

struct Lease {
    rpc: Arc<dyn Rpc>,
    cursor: Arc<HelperCursor>,
    slot: u64,
    codecs: Vec<codec::CodecKind>,
    independent_capture: bool,
    relative_mouse: bool,
    desktop_video: bool,
    next_encoder: AtomicU64,
    next_capture: AtomicU64,
    next_frame: AtomicU64,
    main_capture: AtomicU64,
}

impl Lease {
    fn call(&self, command: Command, blob: Vec<u8>) -> io::Result<Packet<Response>> {
        let response = self.rpc.call(Packet {
            message: Request {
                slot: self.slot,
                command,
            },
            blob,
        })?;
        if let Response::Error(error) = &response.message {
            return Err(io::Error::other(error.clone()));
        }
        Ok(response)
    }
    fn unit(&self, command: Command) -> io::Result<()> {
        match self.call(command, Vec::new())?.message {
            Response::Ok => Ok(()),
            _ => Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "unexpected helper response",
            )),
        }
    }
    fn notify(&self, command: Command) {
        self.rpc.notify(Packet::new(Request {
            slot: self.slot,
            command,
        }));
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        self.notify(Command::Close);
    }
}

fn capture_error(error: impl std::fmt::Display) -> capture::CaptureError {
    capture::CaptureError::Platform(error.to_string())
}
fn input_error(error: io::Error) -> input::InputError {
    input::InputError::Os {
        operation: "session helper",
        source: error,
    }
}
fn codec_error(error: impl std::fmt::Display) -> codec::Error {
    codec::Error::Codec {
        operation: "session helper",
        message: error.to_string(),
    }
}

/// Creates adapters for a helper with capture and encoding in the same process.
pub fn resources(rpc: Arc<dyn Rpc>, slot: u64) -> kd_core::Result<HostResources> {
    Ok(resources_from_lease(open_lease(rpc, slot, true)?))
}

#[cfg(target_os = "linux")]
pub(crate) async fn resources_async(
    rpc: Arc<dyn Rpc>,
    slot: u64,
) -> kd_core::Result<HostResources> {
    let lease = tokio::task::spawn_blocking(move || open_lease(rpc, slot, false))
        .await
        .map_err(|error| kd_core::Error::Connection(error.to_string()))??;
    Ok(resources_from_lease(lease))
}

fn resources_from_lease(lease: Arc<Lease>) -> HostResources {
    let rebuild = lease.clone();
    HostResources {
        capturer: Box::new(Capture {
            lease: lease.clone(),
            capture_id: None,
            display: None,
            worker: None,
        }),
        cursor: lease.cursor.reader.clone(),
        input: Box::new(Injector {
            lease: lease.clone(),
            modifiers: 0,
            sas_down: false,
        }),
        encoders: Box::new(Encoders(lease)),
        rebuild_input: Box::new(move |displays| {
            rebuild
                .unit(Command::RebuildInput(
                    displays.into_iter().map(Into::into).collect(),
                ))
                .map_err(input_error)?;
            Ok(Box::new(Injector {
                lease: rebuild.clone(),
                modifiers: 0,
                sas_down: false,
            }))
        }),
    }
}

fn open_lease(rpc: Arc<dyn Rpc>, slot: u64, desktop_video: bool) -> kd_core::Result<Arc<Lease>> {
    let response = rpc.call(Packet::new(Request {
        slot,
        command: Command::OpenWithCapabilities,
    }))?;
    let (codecs, independent_capture, relative_mouse) = match response.message {
        Response::Opened {
            codecs,
            independent_capture,
            relative_mouse,
        } => (codecs, independent_capture, relative_mouse),
        message => {
            return Err(kd_core::Error::Connection(format!(
                "helper open failed: {message:?}"
            )));
        }
    };
    let lease = Arc::new(Lease {
        cursor: HelperCursor::for_rpc(&rpc),
        rpc,
        slot,
        codecs: codecs.into_iter().map(Into::into).collect(),
        independent_capture,
        relative_mouse,
        desktop_video,
        next_encoder: AtomicU64::new(1),
        next_capture: AtomicU64::new(1),
        next_frame: AtomicU64::new(1),
        main_capture: AtomicU64::new(0),
    });
    let mut leases = lease.cursor.leases.lock().unwrap();
    leases.retain(|lease| lease.strong_count() != 0);
    leases.push(Arc::downgrade(&lease));
    drop(leases);
    Ok(lease)
}

struct Capture {
    lease: Arc<Lease>,
    capture_id: Option<u64>,
    display: Option<(String, u32)>,
    worker: Option<(Arc<AtomicBool>, JoinHandle<()>)>,
}

impl Capture {
    fn stop_worker(&mut self) -> capture::Result<()> {
        if let Some((stop, worker)) = self.worker.take() {
            stop.store(true, Ordering::Release);
            worker
                .join()
                .map_err(|_| capture_error("helper frame thread panicked"))?;
        }
        Ok(())
    }
}

impl Capturer for Capture {
    fn display_capture_factory(&self) -> Option<capture::DisplayCaptureFactory> {
        if !self.lease.independent_capture {
            return None;
        }
        let lease = self.lease.clone();
        Some(Box::new(move || {
            let capture_id = Some(lease.next_capture.fetch_add(1, Ordering::Relaxed));
            Box::new(Self {
                lease,
                capture_id,
                display: None,
                worker: None,
            })
        }))
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        if !self.lease.independent_capture {
            return None;
        }
        Some(Box::new(Self {
            lease: self.lease.clone(),
            capture_id: Some(self.lease.next_capture.fetch_add(1, Ordering::Relaxed)),
            display: None,
            worker: None,
        }))
    }

    fn display_inventory_factory(&self) -> Option<capture::DisplayCaptureFactory> {
        let lease = self.lease.clone();
        Some(Box::new(move || {
            Box::new(Self {
                lease,
                capture_id: None,
                display: None,
                worker: None,
            })
        }))
    }

    fn displays(&self) -> capture::Result<Vec<capture::DisplayInfo>> {
        match self
            .lease
            .call(Command::Displays, Vec::new())
            .map_err(capture_error)?
            .message
        {
            Response::Displays(displays) => Ok(displays.into_iter().map(Into::into).collect()),
            _ => Err(capture_error("unexpected display response")),
        }
    }
    fn start(
        &mut self,
        display: &str,
        options: capture::CaptureOptions,
    ) -> capture::Result<capture::FrameReceiver> {
        let fps = options.target_fps;
        if self
            .display
            .as_ref()
            .is_some_and(|(current, rate)| current == display && *rate == fps)
        {
            // Dropping the receiver during window capture stops pipe reads.
            // The console helper keeps its display capture and latest frame.
            self.stop_worker()?;
        } else {
            self.stop()?;
            let command = match self.capture_id {
                Some(id) => Command::StartDisplay {
                    id,
                    display: display.into(),
                    fps,
                },
                None => Command::Start {
                    display: display.into(),
                    fps,
                },
            };
            self.lease.unit(command).map_err(capture_error)?;
            if self.capture_id.is_none() {
                self.lease.main_capture.store(0, Ordering::Release);
            }
            self.display = Some((display.into(), fps));
        }
        let (sender, receiver) = capture::frame_channel();
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let lease = self.lease.clone();
        let command = self
            .capture_id
            .map_or(Command::Frame, |id| Command::DisplayFrame { id });
        let worker = thread::Builder::new()
            .name("helper.frames".into())
            .spawn(move || {
                while !stopped.load(Ordering::Acquire) && !sender.is_closed() {
                    match lease.call(command.clone(), Vec::new()) {
                        Ok(Packet {
                            message: Response::Frame(Some(meta)),
                            blob,
                        }) => {
                            let frame = capture::CpuFrame {
                                width: meta.width,
                                height: meta.height,
                                stride: meta.stride,
                                format: meta.format.into(),
                                data: blob.into(),
                                timestamp: Instant::now(),
                                dirty_rects: None,
                            };
                            if frame.validate().is_err() {
                                break;
                            }
                            if !sender.send(frame) {
                                break;
                            }
                        }
                        Ok(Packet {
                            message: Response::Frame(None),
                            ..
                        }) => thread::sleep(Duration::from_millis(2)),
                        Ok(_) => break,
                        Err(error) => {
                            tracing::debug!(%error, "waiting for session helper capture");
                            thread::sleep(Duration::from_millis(100));
                        }
                    }
                }
            })
            .map_err(capture_error)?;
        self.worker = Some((stop, worker));
        Ok(receiver)
    }
    fn stop(&mut self) -> capture::Result<()> {
        self.stop_worker()?;
        if self.display.take().is_some() {
            let command = self
                .capture_id
                .map_or(Command::Stop, |id| Command::StopDisplay { id });
            self.lease.unit(command).map_err(capture_error)?;
        }
        Ok(())
    }
}
impl Drop for Capture {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    struct SingleCapture;

    impl Rpc for SingleCapture {
        fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>> {
            assert!(matches!(
                packet.message.command,
                Command::OpenWithCapabilities
            ));
            Ok(Packet::new(Response::Opened {
                codecs: Vec::new(),
                independent_capture: false,
                relative_mouse: false,
            }))
        }

        fn notify(&self, _: Packet<Request>) {}

        fn secure_attention(&self) -> io::Result<()> {
            Err(io::ErrorKind::Unsupported.into())
        }
    }

    #[tokio::test]
    async fn a_single_capture_helper_does_not_advertise_independent_streams() {
        let resources = resources_async(Arc::new(SingleCapture), 0).await.unwrap();
        assert!(resources.capturer.display_capture_factory().is_none());
        assert!(resources.capturer.independent_display_capturer().is_none());
    }
}

struct HelperCursor {
    rpc: Weak<dyn Rpc>,
    leases: Arc<Mutex<Vec<Weak<Lease>>>>,
    reader: CursorReader,
}

impl HelperCursor {
    fn for_rpc(rpc: &Arc<dyn Rpc>) -> Arc<Self> {
        static CURSORS: Mutex<Vec<Weak<HelperCursor>>> = Mutex::new(Vec::new());
        let rpc = Arc::downgrade(rpc);
        let mut cursors = CURSORS.lock().unwrap();
        cursors.retain(|cursor| cursor.strong_count() != 0);
        if let Some(cursor) = cursors
            .iter()
            .filter_map(Weak::upgrade)
            .find(|cursor| cursor.rpc.ptr_eq(&rpc))
        {
            return cursor;
        }
        let leases = Arc::new(Mutex::new(Vec::<Weak<Lease>>::new()));
        let active = leases.clone();
        let reader = CursorReader::polling(move || {
            move || {
                let lease = active.lock().unwrap().iter().find_map(Weak::upgrade);
                lease.as_deref().map(Self::sample).transpose()
            }
        });
        let cursor = Arc::new(Self {
            rpc,
            leases,
            reader,
        });
        cursors.push(Arc::downgrade(&cursor));
        cursor
    }

    fn sample(lease: &Lease) -> capture::Result<capture::CursorState> {
        let packet = lease
            .call(Command::Cursor, Vec::new())
            .map_err(capture_error)?;
        let Response::Cursor(meta) = packet.message else {
            return Err(capture_error("unexpected cursor response"));
        };
        let pixels = (meta.width as usize)
            .checked_mul(meta.height as usize)
            .ok_or_else(|| capture_error("cursor size overflow"))?;
        let rgba = pixels
            .checked_mul(4)
            .ok_or_else(|| capture_error("cursor size overflow"))?;
        if meta.width > 1024
            || meta.height > 1024
            || packet.blob.len() != rgba + if meta.xor { pixels } else { 0 }
        {
            return Err(capture_error("invalid cursor payload"));
        }
        let mut shape = capture::CursorShape::new(
            meta.width,
            meta.height,
            capture::Point {
                x: meta.hotspot[0],
                y: meta.hotspot[1],
            },
            packet.blob[..rgba].to_vec().into(),
        );
        shape.id = meta.id;
        if meta.xor {
            shape.xor_mask = Some(packet.blob[rgba..].to_vec().into());
        }
        Ok(capture::CursorState {
            shape,
            position_pixels: capture::Point {
                x: meta.pixels[0],
                y: meta.pixels[1],
            },
            position_points: capture::LogicalPoint {
                x: meta.points[0],
                y: meta.points[1],
            },
            display_id: meta.display,
            visible: meta.visible,
        })
    }
}

struct Injector {
    lease: Arc<Lease>,
    modifiers: u8,
    sas_down: bool,
}
impl Injector {
    fn send(&self, input: Input) -> input::Result<()> {
        self.lease.unit(Command::Input(input)).map_err(input_error)
    }
}
impl InputInjector for Injector {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> input::Result<()> {
        self.send(Input::Move { display, x, y })
    }
    fn supports_relative_mouse(&self) -> bool {
        self.lease.relative_mouse
    }
    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> input::Result<()> {
        if !self.supports_relative_mouse() {
            return Err(input::InputError::UnsupportedPlatform);
        }
        self.send(Input::RelativeMove { display, dx, dy })
    }
    fn mouse_button(&mut self, button: input::MouseButton, down: bool) -> input::Result<()> {
        self.send(Input::Button {
            button: match button {
                input::MouseButton::Left => 0,
                input::MouseButton::Middle => 1,
                input::MouseButton::Right => 2,
                input::MouseButton::Back => 3,
                input::MouseButton::Forward => 4,
            },
            down,
        })
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: input::ScrollUnit) -> input::Result<()> {
        self.send(Input::Wheel {
            dx,
            dy,
            pixels: unit == input::ScrollUnit::Pixel,
        })
    }
    fn key(&mut self, hid: input::HidUsage, down: bool) -> input::Result<()> {
        let flag = match hid {
            input::HidUsage(0x0007_00e0) => 1,
            input::HidUsage(0x0007_00e4) => 2,
            input::HidUsage(0x0007_00e2) => 4,
            input::HidUsage(0x0007_00e6) => 8,
            _ => 0,
        };
        if down {
            self.modifiers |= flag;
        } else {
            self.modifiers &= !flag;
        }
        if hid == input::HidUsage::keyboard(0x4c) {
            if self.sas_down {
                if !down {
                    self.sas_down = false;
                }
                return Ok(());
            }
            if down && self.modifiers & 3 != 0 && self.modifiers & 12 != 0 {
                self.send(Input::Release)?;
                self.lease.rpc.secure_attention().map_err(input_error)?;
                self.sas_down = true;
                return Ok(());
            }
        }
        self.send(Input::Key { hid: hid.0, down })
    }
    fn key_char(&mut self, value: char, down: bool) -> input::Result<()> {
        self.send(Input::Character { value, down })
    }
    fn text(&mut self, value: &str) -> input::Result<()> {
        self.send(Input::Text(value.into()))
    }
    fn release_all(&mut self) -> input::Result<()> {
        self.modifiers = 0;
        self.sas_down = false;
        self.send(Input::Release)
    }
}

struct Encoders(Arc<Lease>);
impl EncoderFactory for Encoders {
    fn available(&self) -> &[codec::CodecKind] {
        &self.0.codecs
    }
    fn create(
        &self,
        kind: codec::CodecKind,
        config: codec::EncoderConfig,
    ) -> codec::Result<Box<dyn VideoEncoder>> {
        Ok(Box::new(Encoder::create(self.0.clone(), kind, config)?))
    }
    fn desktop_video(&self) -> Option<&dyn DesktopVideo> {
        self.0.desktop_video.then_some(self)
    }
}

#[async_trait::async_trait(?Send)]
impl DesktopVideo for Encoders {
    fn start(
        &self,
        display: &str,
        fps: u32,
        independent: bool,
    ) -> capture::Result<Box<dyn DesktopCapture>> {
        if independent && !self.0.independent_capture {
            return Err(capture_error("independent display capture unavailable"));
        }
        let id = self.0.next_capture.fetch_add(1, Ordering::Relaxed);
        let mut stream = DesktopStream {
            lease: self.0.clone(),
            id,
            capture: independent.then_some(id),
            display: display.into(),
            started: false,
            pending: None,
            poll_at: tokio::time::Instant::now(),
        };
        stream.set_fps(fps)?;
        Ok(Box::new(stream))
    }

    async fn create_encoder(
        &self,
        kind: codec::CodecKind,
        config: codec::EncoderConfig,
    ) -> codec::Result<Box<dyn DesktopEncoder>> {
        let lease = self.0.clone();
        let encoder = tokio::task::spawn_blocking(move || Encoder::create(lease, kind, config))
            .await
            .map_err(codec_error)??;
        Ok(Box::new(encoder))
    }
}

struct DesktopStream {
    lease: Arc<Lease>,
    id: u64,
    capture: Option<u64>,
    display: String,
    started: bool,
    pending: Option<tokio::task::JoinHandle<io::Result<Option<DesktopFrame>>>>,
    poll_at: tokio::time::Instant,
}

#[async_trait::async_trait(?Send)]
impl DesktopCapture for DesktopStream {
    fn set_fps(&mut self, fps: u32) -> capture::Result<()> {
        let display = self.display.clone();
        let command = match self.capture {
            Some(id) => Command::StartDisplay { id, display, fps },
            None => Command::Start { display, fps },
        };
        self.lease.unit(command).map_err(capture_error)?;
        if self.capture.is_none() {
            self.lease.main_capture.store(self.id, Ordering::Release);
        }
        self.started = true;
        if let Some(pending) = self.pending.take() {
            pending.abort();
        }
        self.poll_at = tokio::time::Instant::now();
        Ok(())
    }

    async fn recv(&mut self, encoder: u64, measured: bool) -> capture::Result<DesktopFrame> {
        loop {
            if self.pending.is_none() {
                tokio::time::sleep_until(self.poll_at).await;
                let lease = self.lease.clone();
                let capture = self.capture;
                self.pending = Some(tokio::task::spawn_blocking(move || {
                    let token = lease.next_frame.fetch_add(1, Ordering::Relaxed);
                    let response = lease.call(
                        Command::FrameInfo {
                            capture,
                            token,
                            encoder,
                            measured,
                        },
                        Vec::new(),
                    )?;
                    let Response::FrameInfo(info) = response.message else {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "unexpected frame information",
                        ));
                    };
                    if !response.blob.is_empty() {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "unexpected frame information payload",
                        ));
                    }
                    info.map(|info| frame_info(capture, token, info))
                        .transpose()
                }));
            }
            // Keep the in-flight RPC across cancellation by the host's select loop.
            let result = self
                .pending
                .as_mut()
                .expect("pending frame information")
                .await;
            self.pending = None;
            if let Some(frame) = result.map_err(capture_error)?.map_err(capture_error)? {
                return Ok(frame);
            }
            self.poll_at = tokio::time::Instant::now() + Duration::from_millis(1);
        }
    }
}

fn frame_info(
    capture: Option<u64>,
    token: u64,
    info: protocol::FrameInfo,
) -> io::Result<DesktopFrame> {
    let received = Instant::now();
    let timestamp = received
        .checked_sub(Duration::from_micros(info.age_us))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid helper capture time"))?;
    let timing = info.timing.map(|timing| {
        let ready = timestamp + Duration::from_micros(timing.ready_after_us.min(info.age_us));
        let dxgi = timing.dxgi.map(
            |[acquire_wait_us, staging_copy_us, map_us, cpu_and_pointer_us]| {
                capture::DxgiCaptureTiming {
                    acquire_wait_us,
                    staging_copy_us,
                    map_us,
                    cpu_and_pointer_us,
                }
            },
        );
        (ready, timing.overwritten, dxgi)
    });
    Ok(DesktopFrame {
        capture,
        token,
        dimensions: (info.width, info.height),
        timestamp,
        timing,
    })
}

impl Drop for DesktopStream {
    fn drop(&mut self) {
        if let Some(pending) = self.pending.take() {
            pending.abort();
        }
        if !self.started {
            return;
        }
        match self.capture {
            Some(id) => self.lease.notify(Command::StopDisplay { id }),
            None if self
                .lease
                .main_capture
                .compare_exchange(self.id, 0, Ordering::AcqRel, Ordering::Acquire)
                .is_ok() =>
            {
                self.lease.notify(Command::Stop)
            }
            None => {}
        }
    }
}

struct Encoder {
    lease: Arc<Lease>,
    id: u64,
    force: bool,
}
impl Encoder {
    fn create(
        lease: Arc<Lease>,
        kind: codec::CodecKind,
        config: codec::EncoderConfig,
    ) -> codec::Result<Self> {
        let id = lease.next_encoder.fetch_add(1, Ordering::Relaxed);
        lease
            .unit(Command::CreateEncoder {
                id,
                codec: kind.into(),
                config: config.into(),
            })
            .map_err(codec_error)?;
        Ok(Self {
            lease,
            id,
            force: true,
        })
    }
}
impl Drop for Encoder {
    fn drop(&mut self) {
        self.lease.notify(Command::DropEncoder { id: self.id });
    }
}
impl VideoEncoder for Encoder {
    fn encode(
        &mut self,
        frame: &codec::RawFrame<'_>,
        force_keyframe: bool,
    ) -> codec::Result<Vec<codec::EncodedPacket>> {
        let (frame, blob) = protocol::RawFrame::pack(frame).map_err(codec_error)?;
        let response = self
            .lease
            .call(
                Command::Encode {
                    id: self.id,
                    frame,
                    force: force_keyframe || self.force,
                },
                blob,
            )
            .map_err(codec_error)?;
        let Response::Encoded(packets) = response.message else {
            return Err(codec_error("unexpected encoder response"));
        };
        let encoded = unpack_video(packets, &response.blob)?;
        self.force = false;
        Ok(encoded)
    }
    fn set_bitrate(&mut self, value: u32) -> codec::Result<()> {
        self.lease
            .unit(Command::Bitrate { id: self.id, value })
            .map_err(codec_error)
    }
    fn set_framerate(&mut self, value: u32) -> codec::Result<()> {
        self.lease
            .unit(Command::Framerate { id: self.id, value })
            .map_err(codec_error)
    }
    fn request_keyframe(&mut self) {
        self.force = true;
    }
}

impl DesktopEncoder for Encoder {
    fn id(&self) -> u64 {
        self.id
    }

    fn encode_display(
        &mut self,
        frame: &DesktopFrame,
        pts: i64,
        force: bool,
        measured: bool,
    ) -> codec::Result<DesktopEncode> {
        let response = self
            .lease
            .call(
                Command::EncodeDisplay {
                    id: self.id,
                    capture: frame.capture,
                    token: frame.token,
                    pts,
                    force: force || self.force,
                    measured,
                },
                Vec::new(),
            )
            .map_err(codec_error)?;
        let Response::EncodedDisplay { packets, timing } = response.message else {
            return Err(codec_error("unexpected desktop encoder response"));
        };
        let packets = unpack_video(packets, &response.blob)?;
        self.force = false;
        Ok(DesktopEncode {
            packets,
            elapsed: Duration::from_micros(timing.elapsed_us),
            capture_to_encode: timing.capture_to_encode_us.map(Duration::from_micros),
            stages: timing
                .stages
                .map(|[color, sample, processing]| codec::EncodeStageTiming {
                    color_conversion: Duration::from_micros(color),
                    input_sample: Duration::from_micros(sample),
                    codec_processing: Duration::from_micros(processing),
                }),
        })
    }
}

fn unpack_video(
    packets: Vec<protocol::Encoded>,
    mut data: &[u8],
) -> codec::Result<Vec<codec::EncodedPacket>> {
    let mut encoded = Vec::with_capacity(packets.len());
    for packet in packets {
        let (bytes, rest) = data
            .split_at_checked(packet.length)
            .ok_or_else(|| codec_error("truncated encoded frame"))?;
        encoded.push(codec::EncodedPacket {
            data: bytes.into(),
            keyframe: packet.keyframe,
            pts: packet.pts,
        });
        data = rest;
    }
    if !data.is_empty() {
        return Err(codec_error("unexpected encoded frame bytes"));
    }
    Ok(encoded)
}

/// Interactive assistance proxy. Native objects stay inside the current console helper.
pub struct Assistance {
    rpc: Arc<dyn Rpc>,
    next: AtomicU64,
}
impl Assistance {
    /// Shares the service's authenticated local helper pipe.
    pub fn new(rpc: Arc<dyn Rpc>) -> Arc<Self> {
        Arc::new(Self {
            rpc,
            next: AtomicU64::new(1_000_000),
        })
    }
    fn request(&self, slot: u64, command: Command) -> kd_assist::Result<Packet<Response>> {
        let response = self.rpc.call(Packet::new(Request { slot, command }))?;
        if let Response::Error(error) = &response.message {
            return Err(kd_assist::Error::Platform(error.clone()));
        }
        Ok(response)
    }
}
#[cfg(windows)]
impl kd_assist::annotation::Overlay for Assistance {
    fn apply(&self, update: kd_assist::annotation::Update) -> kd_assist::Result<()> {
        match self.request(0, Command::Annotation(update))?.message {
            Response::Ok => Ok(()),
            _ => Err(kd_assist::Error::Platform(
                "unexpected annotation response".into(),
            )),
        }
    }
}

struct PrivacyLease {
    rpc: Arc<dyn Rpc>,
    slot: u64,
}
impl kd_assist::system::PrivacyGuard for PrivacyLease {}
impl Drop for PrivacyLease {
    fn drop(&mut self) {
        self.rpc.notify(Packet::new(Request {
            slot: self.slot,
            command: Command::Privacy {
                enabled: false,
                block_input: false,
            },
        }));
    }
}
impl kd_assist::system::SystemBackend for Assistance {
    fn power(&self, action: kd_assist::system::PowerAction) -> kd_assist::Result<()> {
        use kd_assist::system::{NativeSystem, PowerAction};
        if action == PowerAction::Restart {
            return NativeSystem.power(action);
        }
        self.request(
            0,
            Command::Power {
                action: if action == PowerAction::Lock { 1 } else { 2 },
            },
        )?;
        Ok(())
    }
    fn privacy(
        &self,
        block_input: bool,
    ) -> kd_assist::Result<Box<dyn kd_assist::system::PrivacyGuard>> {
        let slot = self.next.fetch_add(1, Ordering::Relaxed);
        self.request(
            slot,
            Command::Privacy {
                enabled: true,
                block_input,
            },
        )?;
        Ok(Box::new(PrivacyLease {
            rpc: self.rpc.clone(),
            slot,
        }))
    }
}
impl kd_assist::audio::AudioBackend for Assistance {
    fn capture(&self) -> kd_assist::Result<kd_assist::audio::Capture> {
        let slot = self.next.fetch_add(1, Ordering::Relaxed);
        self.request(slot, Command::AudioStart)?;
        let rpc = self.rpc.clone();
        let (send, frames) = tokio::sync::mpsc::channel(3);
        thread::Builder::new()
            .name("service.audio".into())
            .spawn(move || {
                while !send.is_closed() {
                    let response = rpc.call(Packet::new(Request {
                        slot,
                        command: Command::AudioRead,
                    }));
                    let Ok(response) = response else {
                        break;
                    };
                    if !matches!(response.message, Response::Audio) {
                        break;
                    }
                    if response.blob.is_empty() {
                        continue;
                    }
                    if response.blob.len() != kd_assist::audio::FRAME_SAMPLES * 4 {
                        break;
                    }
                    let samples = response
                        .blob
                        .chunks_exact(4)
                        .map(|bytes| f32::from_le_bytes(bytes.try_into().expect("sample")))
                        .collect();
                    let _ = send.try_send(samples);
                }
                rpc.notify(Packet::new(Request {
                    slot,
                    command: Command::AudioStop,
                }));
            })?;
        Ok(kd_assist::audio::Capture::from_receiver(frames))
    }
    fn playback(&self) -> kd_assist::Result<Box<dyn kd_assist::audio::Playback>> {
        kd_assist::audio::NativeAudio.playback()
    }
}

#[cfg(windows)]
pub(crate) fn local_activity(
    rpc: Arc<dyn Rpc>,
) -> tokio::sync::watch::Receiver<Option<tokio::time::Instant>> {
    let (observed, receiver) = tokio::sync::watch::channel(None);
    tokio::task::spawn_blocking(move || {
        let mut last_id = None;
        while !observed.is_closed() {
            let packet = Packet::new(Request {
                slot: 1,
                command: Command::HardwareActivity,
            });
            let recent = rpc
                .call(packet)
                .ok()
                .and_then(|response| match response.message {
                    Response::HardwareActivity(Some((id, age))) if age < 1500 => Some((id, age)),
                    _ => None,
                });
            if let Some((id, age)) = recent
                && last_id != Some(id)
                && let Some(at) =
                    tokio::time::Instant::now().checked_sub(Duration::from_millis(age))
            {
                last_id = Some(id);
                observed.send_replace(Some(at));
            }
            thread::park_timeout(Duration::from_millis(40));
        }
    });
    receiver
}
