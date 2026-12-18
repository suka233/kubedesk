use super::*;
use crate::{
    helper,
    protocol::{Codec, Geometry, Input},
};
use kd_core::internal::{
    kd_codec as codec,
    kd_input::{self as input, InputInjector},
    kd_session::runtime::{EncoderFactory, HostResources},
};
use std::{
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::Instant,
};
use tokio::io::DuplexStream;

const SLOT: u64 = 1;
const ENCODER: u64 = 2;
const SLOW_ENCODE: Duration = Duration::from_millis(50);

enum Transport {
    Shared(DuplexStream),
    Dedicated(Pipes<DuplexStream>),
}

struct Broker {
    main: queue::Sender<Call>,
    input: queue::Sender<Call>,
}

impl Broker {
    fn request(&self, command: Command) -> Packet<Response> {
        let response = call(&self.main, || Some(self.input.clone()), request(command)).unwrap();
        assert!(
            !matches!(response.message, Response::Error(_)),
            "{response:?}"
        );
        response
    }
}

fn request(command: Command) -> Packet<Request> {
    Packet::new(Request {
        slot: SLOT,
        command,
    })
}

async fn start(
    dedicated: bool,
    replay: Arc<Mutex<Replay>>,
    login: Arc<AtomicBool>,
    factory: impl Fn() -> kd_core::Result<HostResources> + Send + Clone + 'static,
) -> (Broker, JoinHandle<()>) {
    let (main, mut child) = tokio::io::duplex(4096);
    let main_factory = factory.clone();
    let main_helper = thread::spawn(move || {
        runtime()
            .block_on(helper::serve_inner(
                &mut child,
                main_factory,
                false,
                dedicated,
                None,
            ))
            .unwrap();
    });
    let (main_tx, mut main_rx) = Call::queue();
    let (mut transport, input_tx, input_helper) = if dedicated {
        let (input, mut child) = tokio::io::duplex(4096);
        let worker = thread::spawn(move || {
            runtime()
                .block_on(helper::serve_input(&mut child, factory, false, None))
                .unwrap();
        });
        let mut pipes = Pipes::new(
            main,
            input,
            (1, 1),
            move || {
                login
                    .load(Ordering::Acquire)
                    .then_some(())
                    .ok_or_else(disconnected)
            },
            replay.clone(),
        );
        let commands = replay.lock().unwrap().commands();
        pipes.restore(commands).await.unwrap();
        assert!(pipes.is_connected());
        let input_tx = pipes.input().clone();
        (Transport::Dedicated(pipes), input_tx, Some(worker))
    } else {
        (Transport::Shared(main), main_tx.clone(), None)
    };
    let broker = tokio::spawn(async move {
        while let Some(call) = main_rx.recv().await {
            let result = match &mut transport {
                Transport::Shared(main) => {
                    exchange(main, &call.packet, (1, 1), REQUEST_TIMEOUT).await
                }
                Transport::Dedicated(pipes) => pipes.exchange(&call.packet).await,
            };
            if matches!(&result, Ok(response) if !matches!(response.message, Response::Error(_))) {
                replay.lock().unwrap().record(&call.packet.message);
            }
            call.finish(result);
        }
        match transport {
            Transport::Shared(stream) => drop(stream),
            Transport::Dedicated(pipes) => pipes.release().await,
        }
        main_helper.join().unwrap();
        if let Some(worker) = input_helper {
            worker.join().unwrap();
        }
    });
    (
        Broker {
            main: main_tx,
            input: input_tx,
        },
        broker,
    )
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
}

#[derive(Debug, PartialEq)]
enum Event {
    Move(u64, f64, f64),
    Relative(u64, i32, i32),
    Button(input::MouseButton, bool),
    Wheel(f64, f64, input::ScrollUnit),
    Key(u32, bool),
    Character(char, bool),
    Text(String),
    Release,
}

struct Injected {
    event: Event,
    at: Instant,
    width: u32,
}

#[derive(Clone)]
struct Probe {
    injected: Arc<Mutex<Vec<Injected>>>,
    encoding: mpsc::Sender<()>,
    encoded: Arc<Mutex<Option<Instant>>>,
}

impl Probe {
    fn new() -> (Self, mpsc::Receiver<()>) {
        let (encoding, started) = mpsc::channel();
        (
            Self {
                injected: Arc::default(),
                encoding,
                encoded: Arc::default(),
            },
            started,
        )
    }

    fn factory(&self) -> impl Fn() -> kd_core::Result<HostResources> + Clone + Send + 'static {
        let probe = self.clone();
        move || {
            let mut resources = kd_core::pattern_resources()?;
            resources.encoders = Box::new(probe.clone());
            resources.input = Box::new(FakeInput {
                probe: probe.clone(),
                width: 0,
            });
            let probe = probe.clone();
            resources.rebuild_input = Box::new(move |displays| {
                Ok(Box::new(FakeInput {
                    probe: probe.clone(),
                    width: displays[0].pixel_width,
                }))
            });
            Ok(resources)
        }
    }
}

struct FakeInput {
    probe: Probe,
    width: u32,
}

impl FakeInput {
    fn record(&self, event: Event) -> input::Result<()> {
        self.probe.injected.lock().unwrap().push(Injected {
            event,
            at: Instant::now(),
            width: self.width,
        });
        Ok(())
    }
}

impl InputInjector for FakeInput {
    fn supports_relative_mouse(&self) -> bool {
        true
    }
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> input::Result<()> {
        self.record(Event::Move(display, x, y))
    }
    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> input::Result<()> {
        self.record(Event::Relative(display, dx, dy))
    }
    fn mouse_button(&mut self, button: input::MouseButton, down: bool) -> input::Result<()> {
        self.record(Event::Button(button, down))
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: input::ScrollUnit) -> input::Result<()> {
        self.record(Event::Wheel(dx, dy, unit))
    }
    fn key(&mut self, usage: input::HidUsage, down: bool) -> input::Result<()> {
        self.record(Event::Key(usage.0, down))
    }
    fn key_char(&mut self, value: char, down: bool) -> input::Result<()> {
        self.record(Event::Character(value, down))
    }
    fn text(&mut self, text: &str) -> input::Result<()> {
        self.record(Event::Text(text.into()))
    }
    fn release_all(&mut self) -> input::Result<()> {
        self.record(Event::Release)
    }
}

impl EncoderFactory for Probe {
    fn available(&self) -> &[codec::CodecKind] {
        &[codec::CodecKind::Vp8]
    }
    fn create(
        &self,
        _: codec::CodecKind,
        _: codec::EncoderConfig,
    ) -> codec::Result<Box<dyn codec::VideoEncoder>> {
        Ok(Box::new(self.clone()))
    }
}

impl codec::VideoEncoder for Probe {
    fn encode(
        &mut self,
        frame: &codec::RawFrame<'_>,
        force: bool,
    ) -> codec::Result<Vec<codec::EncodedPacket>> {
        self.encoding.send(()).unwrap();
        thread::sleep(SLOW_ENCODE);
        *self.encoded.lock().unwrap() = Some(Instant::now());
        Ok(vec![codec::EncodedPacket {
            data: vec![0],
            keyframe: force,
            pts: frame.pts,
        }])
    }
    fn set_bitrate(&mut self, _: u32) -> codec::Result<()> {
        Ok(())
    }
    fn set_framerate(&mut self, _: u32) -> codec::Result<()> {
        Ok(())
    }
    fn request_keyframe(&mut self) {}
}

#[tokio::test]
async fn input_reaches_the_injector_in_order_during_a_slow_encode() {
    for dedicated in [false, true] {
        let (probe, encoding) = Probe::new();
        let (broker, worker) = start(
            dedicated,
            Arc::default(),
            Arc::new(AtomicBool::new(true)),
            probe.factory(),
        )
        .await;
        tokio::task::spawn_blocking(move || {
            assert!(matches!(broker.request(Command::OpenWithCapabilities).message, Response::Opened { relative_mouse: true, .. }));
            let Response::Displays(displays) = broker.request(Command::Displays).message else { panic!("expected displays") };
            broker.request(Command::Start { display: displays[0].id.clone(), fps: 60 });
            broker.request(Command::CreateEncoder { id: ENCODER, codec: Codec::Vp8, config: codec::EncoderConfig::default().into() });
            let deadline = Instant::now() + Duration::from_secs(2);
            loop {
                if matches!(broker.request(Command::FrameInfo { capture: None, token: 1, encoder: ENCODER, measured: false }).message, Response::FrameInfo(Some(_))) {
                    break;
                }
                assert!(Instant::now() < deadline, "capture did not publish a frame");
                thread::sleep(Duration::from_millis(1));
            }
            let sent = thread::scope(|scope| {
                let encode = scope.spawn(|| broker.request(Command::EncodeDisplay {
                    id: ENCODER, capture: None, token: 1, pts: 1, force: false, measured: false,
                }));
                encoding.recv_timeout(Duration::from_secs(2)).unwrap();
                let sent = Instant::now();
                for event in [
                    Input::Move { display: 7, x: 0.25, y: 0.75 },
                    Input::Button { button: 0, down: true },
                    Input::RelativeMove { display: 7, dx: -3, dy: 2 },
                    Input::Wheel { dx: 0.0, dy: 2.0, pixels: false },
                    Input::Key { hid: 0x0007_0004, down: true },
                    Input::Character { value: '界', down: true },
                    Input::Text("example".into()),
                    Input::Key { hid: 0x0007_0004, down: false },
                    Input::Button { button: 0, down: false },
                    Input::Release,
                ] {
                    broker.request(Command::Input(event));
                }
                assert!(matches!(encode.join().unwrap().message, Response::EncodedDisplay { packets, .. } if packets.len() == 1));
                sent
            });
            let injected = probe.injected.lock().unwrap();
            let expected = [
                Event::Move(7, 0.25, 0.75),
                Event::Button(input::MouseButton::Left, true),
                Event::Relative(7, -3, 2),
                Event::Wheel(0.0, 2.0, input::ScrollUnit::Line),
                Event::Key(0x0007_0004, true),
                Event::Character('界', true),
                Event::Text("example".into()),
                Event::Key(0x0007_0004, false),
                Event::Button(input::MouseButton::Left, false),
                Event::Release,
            ];
            assert!(injected.iter().map(|event| &event.event).eq(&expected));
            let encoded = probe.encoded.lock().unwrap().unwrap();
            let latency = injected[0].at.duration_since(sent);
            eprintln!("dedicated={dedicated} enqueue-to-inject={latency:?}");
            if dedicated {
                assert!(latency < Duration::from_millis(10), "input waited {latency:?}");
                assert!(injected.last().unwrap().at < encoded);
            } else {
                assert!(injected[0].at >= encoded);
            }
        }).await.unwrap();
        worker.await.unwrap();
    }
}

#[tokio::test]
async fn slow_kvm_display_query_leaves_the_desktop_connected() {
    use crate::protocol::{KVM_SLOT, KvmCapture};

    let (main, mut main_helper) = tokio::io::duplex(4096);
    let (input, mut input_helper) = tokio::io::duplex(4096);
    let mut pipes = Pipes::new(main, input, (1, 1), || Ok(()), Arc::default());
    let sender = pipes.input().clone();
    let refresh = tokio::task::spawn_blocking(move || {
        call_kvm(
            &sender,
            Packet::new(Request {
                slot: KVM_SLOT,
                command: Command::Displays,
            }),
        )
    });
    let query = protocol::read::<Request>(&mut input_helper).await.unwrap();
    assert_eq!(query.message.slot, KVM_SLOT);
    assert!(matches!(query.message.command, Command::Displays));
    assert_eq!(
        refresh.await.unwrap().unwrap_err().kind(),
        io::ErrorKind::TimedOut
    );
    // Keep the display query in flight until the worker has had a chance to
    // observe the caller's deadline.
    tokio::time::sleep(Duration::from_millis(25)).await;
    assert!(
        pipes.is_connected(),
        "the slow display query closed the input pipe"
    );

    let main_query = request(Command::Displays);
    let (reply, ()) = tokio::join!(pipes.exchange(&main_query), async {
        let query = protocol::read::<Request>(&mut main_helper).await.unwrap();
        assert!(matches!(query.message.command, Command::Displays));
        protocol::write(&mut main_helper, &Packet::new(Response::Displays(vec![])))
            .await
            .unwrap();
    });
    assert!(matches!(reply.unwrap().message, Response::Displays(_)));

    let (expired, expired_reply) = oneshot::channel();
    pipes
        .input()
        .try_send(Call {
            packet: Packet::new(Request {
                slot: KVM_SLOT,
                command: Command::Cursor,
            }),
            reply: ReplyTo::Broker(expired),
            expires: Some(Instant::now()),
        })
        .unwrap();
    protocol::write(
        &mut input_helper,
        &Packet::new(Response::KvmDisplays(vec![])),
    )
    .await
    .unwrap();
    assert_eq!(
        expired_reply.await.unwrap().unwrap_err().kind(),
        io::ErrorKind::TimedOut
    );

    let (reply, ()) = tokio::join!(
        pipes.input_control(KVM_SLOT, Command::Kvm(KvmCapture::Status)),
        async {
            let query = protocol::read::<Request>(&mut input_helper).await.unwrap();
            assert!(matches!(
                query.message.command,
                Command::Kvm(KvmCapture::Status)
            ));
            protocol::write(
                &mut input_helper,
                &Packet::new(Response::KvmStatus {
                    locked: false,
                    secure_input: false,
                }),
            )
            .await
            .unwrap();
        }
    );
    assert!(matches!(reply.unwrap().message, Response::KvmStatus { .. }));
}

#[tokio::test]
async fn replacement_replays_input_geometry_and_discards_old_input() {
    let (probe, _encoding) = Probe::new();
    let replay = Arc::new(Mutex::new(Replay::default()));
    let login = Arc::new(AtomicBool::new(true));
    let (old, worker) = start(true, replay.clone(), login.clone(), probe.factory()).await;
    let old_input = old.input.clone();
    let width = 1600;
    tokio::task::spawn_blocking(move || {
        old.request(Command::OpenWithCapabilities);
        old.request(Command::RebuildInput(vec![Geometry {
            id: 7,
            width,
            height: 900,
            scale: 1.0,
            origin: [0.0, 0.0],
        }]));
        old.request(Command::Input(Input::Key {
            hid: 0x0007_0004,
            down: true,
        }));
        login.store(false, Ordering::Release);
        let result = call(
            &old.main,
            || Some(old.input.clone()),
            request(Command::Input(Input::Text("old login".into()))),
        );
        assert_eq!(result.unwrap_err().kind(), io::ErrorKind::NotConnected);
    })
    .await
    .unwrap();
    worker.await.unwrap();
    {
        let mut injected = probe.injected.lock().unwrap();
        let mut active = injected.iter().filter(|event| event.width == width);
        assert_eq!(active.next().unwrap().event, Event::Key(0x0007_0004, true));
        assert_eq!(active.next().unwrap().event, Event::Release);
        assert!(active.all(|event| event.event == Event::Release));
        injected.clear();
    }

    let (replacement, worker) = start(
        true,
        replay,
        Arc::new(AtomicBool::new(true)),
        probe.factory(),
    )
    .await;
    tokio::task::spawn_blocking(move || {
        let stale = call(
            &replacement.main,
            || Some(old_input),
            request(Command::Input(Input::Text("old helper".into()))),
        );
        assert_eq!(stale.unwrap_err().kind(), io::ErrorKind::NotConnected);
        replacement.request(Command::Input(Input::RelativeMove {
            display: 7,
            dx: 1,
            dy: -2,
        }));
        replacement.request(Command::Close);
    })
    .await
    .unwrap();
    worker.await.unwrap();
    let injected = probe.injected.lock().unwrap();
    let mut active = injected
        .iter()
        .filter(|event| event.event != Event::Release);
    let new_move = active.next().unwrap();
    assert_eq!(
        (new_move.width, &new_move.event),
        (width, &Event::Relative(7, 1, -2))
    );
    assert!(active.next().is_none());
}
