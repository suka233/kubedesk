use kd_agent::{
    helper,
    protocol::{self, Command, Packet, Request, Response},
    proxy::{self, Rpc},
    replay::Replay,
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
    sas: AtomicUsize,
}

fn helper_stream() -> (DuplexStream, thread::JoinHandle<()>) {
    let (service, mut child) = tokio::io::duplex(4096);
    let task = thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime
            .block_on(helper::serve(&mut child, kd_core::pattern_resources))
            .unwrap();
    });
    (service, task)
}

impl Bridge {
    fn new() -> (Arc<Self>, thread::JoinHandle<()>) {
        let (sender, receiver) = mpsc::sync_channel::<Call>(64);
        let bridge = Arc::new(Self {
            sender,
            restart: Arc::new(AtomicBool::new(false)),
            commands: Arc::new(Mutex::new(Vec::new())),
            sas: AtomicUsize::new(0),
        });
        let restart = bridge.restart.clone();
        let commands = bridge.commands.clone();
        let worker = thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            let (mut stream, mut helper) = helper_stream();
            let mut replay = Replay::default();
            while let Ok(call) = receiver.recv() {
                if restart.swap(false, Ordering::AcqRel) {
                    drop(stream);
                    helper.join().unwrap();
                    (stream, helper) = helper_stream();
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
    let (bridge, worker) = Bridge::new();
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
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    Some(host_node.public_key()),
                    config(),
                )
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
            .filter(|c| matches!(c, Command::Encode { .. }))
            .count()
            >= 40
    );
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
