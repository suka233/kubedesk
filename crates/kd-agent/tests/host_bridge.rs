use kd_agent::{
    helper,
    protocol::{self, Command, Packet, Request, Response},
    proxy::{self, Rpc},
    replay::Replay,
};
use kd_core::internal::{
    kd_capture as capture, kd_codec as codec,
    kd_input::{self as input, InputInjector},
    kd_session::runtime::{EncoderFactory, HostResources, VideoTimingEvent, with_video_timing},
};
use kd_core::{Approval, ConnectConfig, HostConfig, InputEvent, Node, NodeConfig, Permission};
use std::{
    io,
    rc::Rc,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};
use tokio::{io::DuplexStream, runtime::Runtime, task::LocalSet};

struct Call {
    packet: Packet<Request>,
    reply: mpsc::SyncSender<io::Result<Packet<Response>>>,
}
struct Bridge {
    sender: mpsc::SyncSender<Call>,
    restart: Arc<AtomicBool>,
    commands: Arc<Mutex<Vec<Command>>>,
    bytes: Arc<Mutex<VideoBytes>>,
    sas: AtomicUsize,
}

#[derive(Default)]
struct VideoBytes {
    raw_to_helper: usize,
    raw_to_service: usize,
    encoded_to_service: usize,
}

fn helper_stream(
    factory: impl Fn() -> kd_core::Result<HostResources> + Send + 'static,
) -> (DuplexStream, thread::JoinHandle<()>) {
    let (service, mut child) = tokio::io::duplex(4096);
    let task = thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime
            .block_on(helper::serve(&mut child, factory))
            .unwrap();
    });
    (service, task)
}

impl Bridge {
    fn new() -> (Arc<Self>, thread::JoinHandle<()>) {
        Self::with_factory(kd_core::pattern_resources)
    }

    fn with_factory(
        factory: impl Fn() -> kd_core::Result<HostResources> + Clone + Send + 'static,
    ) -> (Arc<Self>, thread::JoinHandle<()>) {
        let (sender, receiver) = mpsc::sync_channel::<Call>(64);
        let bridge = Arc::new(Self {
            sender,
            restart: Arc::new(AtomicBool::new(false)),
            commands: Arc::new(Mutex::new(Vec::new())),
            bytes: Arc::new(Mutex::new(VideoBytes::default())),
            sas: AtomicUsize::new(0),
        });
        let restart = bridge.restart.clone();
        let commands = bridge.commands.clone();
        let bytes = bridge.bytes.clone();
        let worker = thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            let (mut stream, mut helper) = helper_stream(factory.clone());
            let mut replay = Replay::default();
            while let Ok(call) = receiver.recv() {
                if restart.swap(false, Ordering::AcqRel) {
                    drop(stream);
                    helper.join().unwrap();
                    (stream, helper) = helper_stream(factory.clone());
                    for command in replay.commands() {
                        let response =
                            exchange(&runtime, &mut stream, &Packet::new(command)).unwrap();
                        assert!(!matches!(response.message, Response::Error(_)));
                    }
                }
                commands
                    .lock()
                    .unwrap()
                    .push(call.packet.message.command.clone());
                let result = exchange(&runtime, &mut stream, &call.packet);
                {
                    let mut bytes = bytes.lock().unwrap();
                    match call.packet.message.command {
                        Command::Encode { .. } => bytes.raw_to_helper += call.packet.blob.len(),
                        Command::EncodeDisplay { .. } | Command::FrameInfo { .. } => {
                            assert!(call.packet.blob.is_empty());
                        }
                        _ => {}
                    }
                    if let Ok(response) = &result {
                        match response.message {
                            Response::Frame(_) => bytes.raw_to_service += response.blob.len(),
                            Response::Encoded(_) | Response::EncodedDisplay { .. } => {
                                bytes.encoded_to_service += response.blob.len();
                            }
                            Response::FrameInfo(_) => assert!(response.blob.is_empty()),
                            _ => {}
                        }
                    }
                }
                if let Ok(response) = &result
                    && !matches!(response.message, Response::Error(_))
                {
                    replay.record(&call.packet.message);
                }
                let _ = call.reply.send(result);
            }
            drop(stream);
            helper.join().unwrap();
            assert!(
                replay.commands().is_empty(),
                "all resource leases must close"
            );
        });
        (bridge, worker)
    }
}

#[derive(Debug, PartialEq)]
enum Injected {
    Move,
    Relative(u64, i32, i32),
    Button(input::MouseButton, bool),
    Wheel(f64, f64, input::ScrollUnit),
    Key(u32, bool),
}

struct FakeInput(Arc<Mutex<Vec<Injected>>>);

impl FakeInput {
    fn record(&self, event: Injected) -> input::Result<()> {
        self.0.lock().unwrap().push(event);
        Ok(())
    }
}

impl InputInjector for FakeInput {
    fn supports_relative_mouse(&self) -> bool {
        true
    }
    fn mouse_move(&mut self, _: u64, _: f64, _: f64) -> input::Result<()> {
        self.record(Injected::Move)
    }
    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> input::Result<()> {
        self.record(Injected::Relative(display, dx, dy))
    }
    fn mouse_button(&mut self, button: input::MouseButton, down: bool) -> input::Result<()> {
        self.record(Injected::Button(button, down))
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: input::ScrollUnit) -> input::Result<()> {
        self.record(Injected::Wheel(dx, dy, unit))
    }
    fn key(&mut self, usage: input::HidUsage, down: bool) -> input::Result<()> {
        self.record(Injected::Key(usage.0, down))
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
fn exchange(
    runtime: &Runtime,
    stream: &mut DuplexStream,
    packet: &Packet<Request>,
) -> io::Result<Packet<Response>> {
    runtime.block_on(async {
        protocol::write(stream, packet).await?;
        protocol::read(stream).await
    })
}
impl Rpc for Bridge {
    fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>> {
        let (reply, receive) = mpsc::sync_channel(1);
        self.sender
            .send(Call { packet, reply })
            .map_err(io::Error::other)?;
        receive
            .recv_timeout(Duration::from_secs(15))
            .map_err(io::Error::other)?
    }
    fn notify(&self, packet: Packet<Request>) {
        let (reply, _) = mpsc::sync_channel(1);
        let _ = self.sender.send(Call { packet, reply });
    }
    fn secure_attention(&self) -> io::Result<()> {
        self.sas.fetch_add(1, Ordering::Relaxed);
        Ok(())
    }
}

#[tokio::test]
async fn reattaching_to_the_same_display_keeps_the_console_capture() {
    let (bridge, helper) = Bridge::new();
    let mut resources = proxy::resources(bridge.clone(), 1).unwrap();
    let display = resources.capturer.displays().unwrap().remove(0);
    for _ in 0..2 {
        let mut frames = resources
            .capturer
            .start(&display.id, Default::default())
            .unwrap();
        let frame = tokio::time::timeout(Duration::from_secs(5), frames.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!((frame.width, frame.height), (display.width, display.height));
    }
    resources.capturer.stop().unwrap();
    let (starts, stops) = {
        let commands = bridge.commands.lock().unwrap();
        (
            commands
                .iter()
                .filter(|cmd| matches!(cmd, Command::Start { .. }))
                .count(),
            commands
                .iter()
                .filter(|cmd| matches!(cmd, Command::Stop))
                .count(),
        )
    };
    drop(resources);
    drop(bridge);
    helper.join().unwrap();
    assert_eq!((starts, stops), (1, 1));
}

struct CaptureProbe {
    inner: Box<dyn capture::Capturer>,
    rates: Arc<Mutex<Vec<u32>>>,
}

impl capture::Capturer for CaptureProbe {
    fn displays(&self) -> capture::Result<Vec<capture::DisplayInfo>> {
        self.inner.displays()
    }
    fn independent_display_capturer(&self) -> Option<Box<dyn capture::Capturer>> {
        Some(Box::new(Self {
            inner: self.inner.independent_display_capturer()?,
            rates: self.rates.clone(),
        }))
    }
    fn start(
        &mut self,
        id: &str,
        options: capture::CaptureOptions,
    ) -> capture::Result<capture::FrameReceiver> {
        self.rates.lock().unwrap().push(options.target_fps);
        self.inner.start(id, options)
    }
    fn stop(&mut self) -> capture::Result<()> {
        self.inner.stop()
    }
}

struct ProbeEncoders;

impl EncoderFactory for ProbeEncoders {
    fn available(&self) -> &[codec::CodecKind] {
        &[codec::CodecKind::Vp8]
    }
    fn create(
        &self,
        _: codec::CodecKind,
        config: codec::EncoderConfig,
    ) -> codec::Result<Box<dyn codec::VideoEncoder>> {
        Ok(Box::new(ProbeEncoder {
            config,
            force: false,
        }))
    }
}

struct ProbeEncoder {
    config: codec::EncoderConfig,
    force: bool,
}

impl codec::VideoEncoder for ProbeEncoder {
    fn encode(
        &mut self,
        frame: &codec::RawFrame<'_>,
        force: bool,
    ) -> codec::Result<Vec<codec::EncodedPacket>> {
        frame.validate()?;
        assert_eq!(
            (frame.width, frame.height),
            (self.config.width, self.config.height)
        );
        // Report the parameters the helper actually applied.
        let mut data = self.config.bitrate_kbps.to_le_bytes().to_vec();
        data.extend(self.config.framerate.to_le_bytes());
        Ok(vec![codec::EncodedPacket {
            data,
            pts: frame.pts,
            keyframe: force && std::mem::take(&mut self.force),
        }])
    }
    fn encode_timed(
        &mut self,
        frame: &codec::RawFrame<'_>,
        force: bool,
    ) -> codec::Result<(Vec<codec::EncodedPacket>, Option<codec::EncodeStageTiming>)> {
        Ok((
            self.encode(frame, force)?,
            Some(codec::EncodeStageTiming {
                color_conversion: Duration::from_micros(3),
                input_sample: Duration::from_micros(5),
                codec_processing: Duration::from_micros(7),
            }),
        ))
    }
    fn set_bitrate(&mut self, bitrate_kbps: u32) -> codec::Result<()> {
        self.config.bitrate_kbps = bitrate_kbps;
        Ok(())
    }
    fn set_framerate(&mut self, fps: u32) -> codec::Result<()> {
        self.config.framerate = fps;
        Ok(())
    }
    fn request_keyframe(&mut self) {
        self.force = true;
    }
}

#[tokio::test]
async fn desktop_pipe_encodes_each_display_and_returns_pixels_only_on_request() {
    let rates = Arc::new(Mutex::new(Vec::new()));
    let capture_rates = rates.clone();
    let (bridge, helper) = Bridge::with_factory(move || {
        let mut resources = kd_core::two_display_pattern_resources()?;
        resources.capturer = Box::new(CaptureProbe {
            inner: resources.capturer,
            rates: capture_rates.clone(),
        });
        resources.encoders = Box::new(ProbeEncoders);
        Ok(resources)
    });
    {
        let resources = proxy::resources(bridge.clone(), 1).unwrap();
        let video = resources.encoders.desktop_video().unwrap();
        let displays = resources.capturer.displays().unwrap();
        let mut streams = Vec::new();
        for (display, independent) in [
            (&displays[0], false),
            (&displays[0], true),
            (&displays[1], true),
        ] {
            let encoder = video
                .create_encoder(
                    codec::CodecKind::Vp8,
                    codec::EncoderConfig {
                        width: display.width,
                        height: display.height,
                        framerate: 60,
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let stream = video.start(&display.id, 60, independent).unwrap();
            streams.push((stream, encoder));
        }
        let mut snapshot_commands = Vec::new();
        for (stream, encoder) in &mut streams {
            let first =
                tokio::time::timeout(Duration::from_secs(5), stream.recv(encoder.id(), true))
                    .await
                    .unwrap()
                    .unwrap();
            assert!(
                encoder
                    .encode_display(&first, 100, false, true)
                    .unwrap()
                    .packets[0]
                    .keyframe
            );
            assert!(
                !encoder
                    .encode_display(&first, 200, false, false)
                    .unwrap()
                    .packets[0]
                    .keyframe
            );
            encoder.request_keyframe();
            assert!(
                encoder
                    .encode_display(&first, 300, false, true)
                    .unwrap()
                    .packets[0]
                    .keyframe
            );

            encoder.set_bitrate(30_000).unwrap();
            encoder.set_framerate(120).unwrap();
            stream.set_fps(120).unwrap();
            assert!(
                encoder
                    .encode_display(&first, 400, false, false)
                    .unwrap()
                    .packets
                    .is_empty()
            );
            let latest =
                tokio::time::timeout(Duration::from_secs(5), stream.recv(encoder.id(), true))
                    .await
                    .unwrap()
                    .unwrap();
            let encoded = encoder.encode_display(&latest, 500, true, true).unwrap();
            assert_eq!(encoded.packets[0].pts, 500);
            assert!(encoded.packets[0].keyframe);
            assert_eq!(encoded.packets[0].data[..4], 30_000u32.to_le_bytes());
            assert_eq!(encoded.packets[0].data[4..], 120u32.to_le_bytes());
            let stages = encoded.stages.unwrap();
            assert_eq!(stages.color_conversion.as_micros(), 3);
            assert_eq!(stages.input_sample.as_micros(), 5);
            assert_eq!(stages.codec_processing.as_micros(), 7);
            assert!(encoded.capture_to_encode.is_some());
            snapshot_commands.push(
                latest
                    .capture
                    .map_or(Command::Frame, |id| Command::DisplayFrame { id }),
            );
        }
        assert_eq!(*rates.lock().unwrap(), [60, 60, 60, 120, 120, 120]);
        {
            let bytes = bridge.bytes.lock().unwrap();
            assert_eq!((bytes.raw_to_helper, bytes.raw_to_service), (0, 0));
            assert_eq!(bytes.encoded_to_service, 3 * 4 * 8);
        }
        for command in snapshot_commands {
            let snapshot = bridge
                .call(Packet::new(Request { slot: 1, command }))
                .unwrap();
            let Response::Frame(Some(meta)) = snapshot.message else {
                panic!("expected snapshot pixels, got {:?}", snapshot.message);
            };
            assert_eq!(snapshot.blob.len(), meta.stride * meta.height as usize);
        }
    }
    assert!(bridge.bytes.lock().unwrap().raw_to_service > 0);
    drop(bridge);
    helper.join().unwrap();
}

fn node(path: &std::path::Path) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(path.into()),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn shared_host_runtime_delivers_video_input_and_survives_helper_replacement() {
    let injected = Arc::new(Mutex::new(Vec::new()));
    let events = injected.clone();
    let (bridge, worker) = Bridge::with_factory(move || {
        let mut resources = kd_core::pattern_resources()?;
        resources.input = Box::new(FakeInput(events.clone()));
        let events = events.clone();
        resources.rebuild_input = Box::new(move |_| Ok(Box::new(FakeInput(events.clone()))));
        Ok(resources)
    });
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let host_node = node(&directory.path().join("host"));
            let viewer = node(&directory.path().join("viewer"));
            let factory = bridge.clone();
            let next = AtomicU64::new(1);
            let mut host = host_node
                .host(HostConfig {
                    approval: Approval::Auto,
                    resources: Some(Rc::new(move || {
                        proxy::resources(factory.clone(), next.fetch_add(1, Ordering::Relaxed))
                    })),
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::View, Permission::Input, Permission::Chat],
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let config = || ConnectConfig {
                permissions: vec![Permission::View, Permission::Input, Permission::Chat],
                ..Default::default()
            };
            let mut session = with_video_timing(viewer.connect_direct(
                host_node.local_addr().unwrap(),
                Some(host_node.public_key()),
                config(),
            ))
            .await
            .unwrap();
            let measurement = session
                .take_diagnostics()
                .unwrap()
                .video_measurement
                .unwrap();
            let mut timings = measurement.subscribe();
            let display = session.displays().await.unwrap().displays[0].id;
            // The helper supports relative input, but only macOS and Windows viewers advertise it.
            let relative_mouse = cfg!(any(target_os = "macos", target_os = "windows"));
            assert_eq!(session.game_mode().relative_mouse_supported, relative_mouse);
            session.set_game_mode(true, 120).await.unwrap();
            let relative_move = session.game_mode_control().try_send_relative_mouse(7, -11);
            if relative_mouse {
                relative_move.unwrap();
            } else {
                assert!(matches!(
                    relative_move,
                    Err(kd_core::FeatureError::Unsupported("relative mouse"))
                ));
            }
            session
                .send_input(InputEvent::MouseButton {
                    button: kd_core::MouseButtonKind::Left,
                    down: true,
                })
                .await
                .unwrap();
            session
                .send_input(InputEvent::MouseButton {
                    button: kd_core::MouseButtonKind::Left,
                    down: false,
                })
                .await
                .unwrap();
            session
                .send_input(InputEvent::Wheel {
                    dx: -2.0,
                    dy: 3.0,
                    unit: kd_core::WheelUnit::Line,
                })
                .await
                .unwrap();
            session
                .send_input(InputEvent::Key {
                    code: "KeyA".into(),
                    down: true,
                })
                .await
                .unwrap();
            session
                .send_input(InputEvent::Key {
                    code: "KeyA".into(),
                    down: false,
                })
                .await
                .unwrap();
            let mut pts = -1;
            for index in 0..40 {
                if index == 20 {
                    bridge.restart.store(true, Ordering::Release);
                }
                let frame = tokio::time::timeout(Duration::from_secs(10), session.next_frame())
                    .await
                    .unwrap()
                    .unwrap();
                assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
                assert!(frame.pixels.pts > pts);
                pts = frame.pixels.pts;
            }
            let mut expected = Vec::new();
            if relative_mouse {
                expected.push(Injected::Relative(display, 7, -11));
            }
            expected.extend([
                Injected::Button(input::MouseButton::Left, true),
                Injected::Button(input::MouseButton::Left, false),
                Injected::Wheel(-2.0, -3.0, input::ScrollUnit::Line),
                Injected::Key(0x0007_0004, true),
                Injected::Key(0x0007_0004, false),
            ]);
            assert_eq!(*injected.lock().unwrap(), expected);
            let received = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let VideoTimingEvent::Received(timing) = timings.recv().await.unwrap() {
                        break timing;
                    }
                }
            })
            .await
            .unwrap();
            assert_eq!(received.display_id, display);
            assert!(received.encoded_bytes > 0);
            host.disconnect_all();
            tokio::time::timeout(Duration::from_secs(5), session.wait_closed())
                .await
                .unwrap();
            drop(session);
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    Some(host_node.public_key()),
                    config(),
                )
                .await
                .unwrap();
            assert!(
                tokio::time::timeout(Duration::from_secs(10), session.next_frame())
                    .await
                    .unwrap()
                    .is_some()
            );
            session.close().await.unwrap();
            host.stop().await.unwrap();
            drop(host);
            drop(host_node);
            drop(viewer);
        })
        .await;
    let commands = bridge.commands.lock().unwrap();
    assert!(
        commands
            .iter()
            .filter(|c| matches!(c, Command::EncodeDisplay { .. }))
            .count()
            >= 40
    );
    assert!(commands.iter().any(|command| matches!(
        command,
        Command::StartDisplay { fps: 120, .. } | Command::Start { fps: 120, .. }
    )));
    assert!(!commands.iter().any(|command| matches!(
        command,
        Command::Frame | Command::DisplayFrame { .. } | Command::Encode { .. }
    )));
    {
        let bytes = bridge.bytes.lock().unwrap();
        assert_eq!((bytes.raw_to_helper, bytes.raw_to_service), (0, 0));
        assert!(bytes.encoded_to_service > 0);
    }
    assert_eq!(
        commands
            .iter()
            .filter(|c| matches!(c, Command::Input(protocol::Input::Key { .. })))
            .count(),
        2
    );
    assert!(
        commands
            .iter()
            .any(|c| matches!(c, Command::Input(protocol::Input::Release)))
    );
    drop(commands);
    drop(bridge);
    worker.join().unwrap();
}

#[test]
fn secure_attention_is_intercepted_after_authorized_input_without_sending_delete() {
    use kd_core::internal::kd_input::HidUsage;
    let (bridge, worker) = Bridge::new();
    {
        let mut resources = proxy::resources(bridge.clone(), 1).unwrap();
        resources.input.key(HidUsage::keyboard(0xe0), true).unwrap();
        resources.input.key(HidUsage::keyboard(0xe2), true).unwrap();
        resources.input.key(HidUsage::keyboard(0x4c), true).unwrap();
        resources.input.key(HidUsage::keyboard(0x4c), true).unwrap();
        resources
            .input
            .key(HidUsage::keyboard(0xe0), false)
            .unwrap();
        resources
            .input
            .key(HidUsage::keyboard(0x4c), false)
            .unwrap();
        resources.input.release_all().unwrap();
    }
    assert_eq!(bridge.sas.load(Ordering::Relaxed), 1);
    assert!(
        !bridge
            .commands
            .lock()
            .unwrap()
            .iter()
            .any(|command| matches!(
                command,
                Command::Input(protocol::Input::Key {
                    hid: 0x0007_004c,
                    ..
                })
            ))
    );
    drop(bridge);
    worker.join().unwrap();
}
