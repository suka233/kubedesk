#[path = "../../kd-session/tests/support/clipboard.rs"]
mod clipboard;

use clipboard::{BytesProvider, FakeClipboard};
use kd_agent::{
    user_resources::{BoundResources, RemoteClipboard, Server},
    user_rpc::Endpoint,
};
use kd_core::internal::kd_session::{
    self,
    runtime::{FeatureAvailability, FeatureLease, FileBackend},
};
use kd_core::{
    Approval, Clipboard, ClipboardContent, ConnectConfig, HostConfig, Node, NodeConfig,
    Permission as P, TransferEvent,
};
use std::{
    io::Read,
    path::PathBuf,
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::watch,
    task::LocalSet,
};

struct Login {
    peer: Arc<Endpoint>,
    worker: Arc<Endpoint>,
    server: Arc<Server>,
    available: watch::Sender<bool>,
    root: PathBuf,
}
#[derive(Default)]
struct Console(Mutex<Option<Login>>);
impl Console {
    fn login(&self, root: PathBuf, clipboard: Arc<FakeClipboard>) {
        assert!(self.0.lock().unwrap().is_none());
        let (service, worker) = tokio::io::duplex(4096);
        let server = Server::new(false);
        let peer = Endpoint::start(service, server.clone());
        let worker = Endpoint::start(
            worker,
            Server::with_clipboard(true, Arc::new(move || Ok(clipboard.clone()))),
        );
        *self.0.lock().unwrap() = Some(Login {
            peer,
            worker,
            server,
            root,
            available: watch::channel(true).0,
        });
    }
    fn logout(&self) {
        if let Some(login) = self.0.lock().unwrap().take() {
            login.available.send_replace(false);
            login.peer.close();
            login.worker.close();
        }
    }
}
struct Rooted {
    backend: Arc<BoundResources>,
    root: PathBuf,
}
#[async_trait::async_trait]
impl FileBackend for Rooted {
    async fn run(
        &self,
        root: Option<PathBuf>,
        grants: watch::Receiver<Vec<P>>,
        channel: kd_fs::MessageChannel,
    ) -> kd_session::Result<()> {
        self.backend
            .run(root.or_else(|| Some(self.root.clone())), grants, channel)
            .await
    }
}
#[async_trait::async_trait]
impl FeatureAvailability for Console {
    async fn acquire(&self) -> kd_session::Result<FeatureLease> {
        let state = self.0.lock().unwrap();
        let login = state.as_ref().ok_or(kd_session::Error::Unavailable)?;
        let backend = Arc::new(BoundResources {
            peer: login.peer.clone(),
        });
        let peer = login.peer.clone();
        let server = login.server.clone();
        Ok(FeatureLease {
            available: login.available.subscribe(),
            voice: None,
            camera: None,
            files: Arc::new(Rooted {
                backend: backend.clone(),
                root: login.root.clone(),
            }),
            terminal: backend,
            clipboard: Arc::new(move || RemoteClipboard::open(peer.clone(), server.clone())),
        })
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn sharing_clipboard_preserves_the_peer_origin_in_the_login_worker() {
    let console = Console::default();
    let directory = tempfile::tempdir().unwrap();
    console.login(
        directory.path().to_owned(),
        Arc::new(FakeClipboard::default()),
    );
    let (peer, server) = {
        let login = console.0.lock().unwrap();
        let login = login.as_ref().unwrap();
        (login.peer.clone(), login.server.clone())
    };
    tokio::task::spawn_blocking(move || {
        let sharing = RemoteClipboard::open_sharing(peer.clone(), server.clone()).unwrap();
        let regular = RemoteClipboard::open(peer, server).unwrap();
        let text = ClipboardContent::Text("example clipboard".into());
        sharing.write_from_peer(text.clone(), [1; 32]).unwrap();
        assert!(sharing.read_from_other_peer([1; 32]).unwrap().is_none());
        assert_eq!(
            sharing
                .read_from_other_peer([2; 32])
                .unwrap()
                .unwrap()
                .contents,
            std::slice::from_ref(&text)
        );
        assert!(regular.read_from_other_peer([2; 32]).unwrap().is_none());
        assert_eq!(regular.read().unwrap().contents, [text]);
    })
    .await
    .unwrap();
    console.logout();
}

fn node(root: PathBuf) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(root),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}
async fn until(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(Duration::from_secs(15), async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
}
async fn completed(events: &mut tokio::sync::broadcast::Receiver<TransferEvent>) {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            match events.recv().await.unwrap() {
                TransferEvent::Completed { .. } => break,
                TransferEvent::Failed { message, .. } => panic!("transfer failed: {message}"),
                _ => {}
            }
        }
    })
    .await
    .unwrap();
}
async fn error(events: &mut tokio::sync::broadcast::Receiver<kd_core::FeatureEvent>) {
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if let kd_core::FeatureEvent::Error(text) = events.recv().await.unwrap() {
                assert_eq!(text, "unavailable");
                return;
            }
        }
    })
    .await
    .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn user_channels_keep_the_session_and_reopen_for_a_new_login() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let root = directory.path().join("first");
            let next_root = directory.path().join("second");
            let local = directory.path().join("local");
            for path in [&root, &next_root, &local] {
                std::fs::create_dir(path).unwrap();
            }
            std::fs::write(next_root.join("second.txt"), b"second login").unwrap();
            let data = vec![43; 180_000];
            std::fs::write(local.join("example.bin"), &data).unwrap();
            let console = Arc::new(Console::default());
            let host_clip: Arc<FakeClipboard> = Arc::default();
            let viewer_clip: Arc<FakeClipboard> = Arc::default();
            console.login(root.clone(), host_clip.clone());
            let host_node = node(directory.path().join("host"));
            let viewer = node(directory.path().join("viewer"));
            let permissions = vec![
                P::FileRead,
                P::FileWrite,
                P::ClipboardRead,
                P::ClipboardWrite,
                P::Terminal,
                P::Tunnel,
                P::Chat,
            ];
            let mut host = host_node
                .host(HostConfig {
                    approval: Approval::Auto,
                    assistance: kd_core::AssistanceOptions {
                        availability: Some(console.clone()),
                        ..Default::default()
                    },
                    policy: kd_core::HostPolicy {
                        permissions: permissions.clone(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    Some(host_node.public_key()),
                    ConnectConfig {
                        permissions,
                        clipboard: Some(viewer_clip.clone()),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let files = session.features().files(local.clone()).await.unwrap();
            let mut progress = files.subscribe();
            files
                .upload(
                    vec!["example.bin".into()],
                    String::new(),
                    kd_core::internal::kd_proto::v1::ConflictPolicy::Overwrite,
                )
                .unwrap();
            completed(&mut progress).await;
            assert_eq!(std::fs::read(root.join("example.bin")).unwrap(), data);
            assert_eq!(
                files.list_remote("").await.unwrap()[0].relative_path,
                "example.bin"
            );
            assert!(files.list_remote("../").await.is_err());
            std::fs::remove_file(local.join("example.bin")).unwrap();
            files
                .download(
                    vec!["example.bin".into()],
                    String::new(),
                    kd_core::internal::kd_proto::v1::ConflictPolicy::Overwrite,
                )
                .unwrap();
            completed(&mut progress).await;
            assert_eq!(std::fs::read(local.join("example.bin")).unwrap(), data);

            let shell = if cfg!(windows) { "cmd.exe" } else { "/bin/sh" };
            let mut terminal = session
                .features()
                .open_terminal(shell, 25, 90)
                .await
                .unwrap();
            terminal
                .write(b"echo user-channel-output\r\nexit\r\n")
                .await
                .unwrap();
            let output = tokio::time::timeout(Duration::from_secs(20), async {
                let mut output = Vec::new();
                loop {
                    match terminal.read().await.unwrap() {
                        kd_core::TerminalEvent::Data(bytes) => output.extend(bytes),
                        kd_core::TerminalEvent::Exit(code) => {
                            assert_eq!(code, 0);
                            return output;
                        }
                    }
                }
            })
            .await
            .unwrap();
            assert!(String::from_utf8_lossy(&output).contains("user-channel-output"));

            session
                .features()
                .set_clipboard_enabled(true)
                .await
                .unwrap();
            // Repeated enabling during startup must reuse the reserved stream.
            session.features().set_clipboard_enabled(true).await.unwrap();
            until(|| host_clip.watchers.load(Ordering::SeqCst) > 0).await;
            viewer_clip.external(vec![ClipboardContent::Text("user text 测试".into())], None);
            until(|| host_clip.contents() == vec![ClipboardContent::Text("user text 测试".into())])
                .await;
            let provider = Arc::new(BytesProvider {
                bytes: vec![71; 750_000],
                opens: Default::default(),
            });
            viewer_clip.external(
                vec![ClipboardContent::Files(vec![kd_core::FileDescriptor {
                    path: "deferred.bin".into(),
                    size: 750_000,
                    modified_unix_ms: None,
                    is_directory: false,
                }])],
                Some(provider.clone()),
            );
            until(|| {
                matches!(
                    host_clip.contents().first(),
                    Some(ClipboardContent::Files(_))
                )
            })
            .await;
            assert_eq!(provider.opens.load(Ordering::SeqCst), 0);
            let remote = host_clip.read().unwrap().file_provider.unwrap();
            let actual = tokio::task::spawn_blocking(move || {
                let mut bytes = Vec::new();
                remote.open(0).unwrap().read_to_end(&mut bytes).unwrap();
                bytes
            })
            .await
            .unwrap();
            assert_eq!(actual, provider.bytes);
            assert_eq!(provider.opens.load(Ordering::SeqCst), 1);

            let source = Arc::new(BytesProvider {
                bytes: vec![19; 330_000],
                opens: Default::default(),
            });
            host_clip.external(vec![ClipboardContent::Files(vec![kd_core::FileDescriptor {
                path: "from-user.bin".into(), size: 330_000,
                modified_unix_ms: None, is_directory: false,
            }])], Some(source.clone()));
            until(|| matches!(viewer_clip.contents().first(), Some(ClipboardContent::Files(files)) if files[0].path == "from-user.bin")).await;
            assert_eq!(source.opens.load(Ordering::SeqCst), 0);
            let remote = viewer_clip.read().unwrap().file_provider.unwrap();
            let actual = tokio::task::spawn_blocking(move || {
                let mut bytes = Vec::new();
                remote.open(0).unwrap().read_to_end(&mut bytes).unwrap();
                bytes
            }).await.unwrap();
            assert_eq!(actual, source.bytes);
            assert_eq!(source.opens.load(Ordering::SeqCst), 1);

            let echo = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let echo_port = echo.local_addr().unwrap().port();
            let echo_task = tokio::spawn(async move {
                let (mut stream, _) = echo.accept().await.unwrap();
                let mut bytes = [0; 4];
                stream.read_exact(&mut bytes).await.unwrap();
                stream.write_all(&bytes).await.unwrap();
            });
            let forward = session
                .features()
                .open_port_forward(0, "127.0.0.1", echo_port)
                .await
                .unwrap();
            let mut socket = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            socket.write_all(b"echo").await.unwrap();
            let mut echoed = [0; 4];
            tokio::time::timeout(Duration::from_secs(10), socket.read_exact(&mut echoed))
                .await
                .unwrap()
                .unwrap();
            assert_eq!(&echoed, b"echo");
            echo_task.await.unwrap();

            let mut active = session
                .features()
                .open_terminal(shell, 24, 80)
                .await
                .unwrap();
            let mut events = session.features().subscribe();
            console.logout();
            assert!(matches!(
                tokio::time::timeout(Duration::from_secs(10), files.list_remote(""))
                    .await
                    .unwrap(),
                Err(kd_session::Error::Unavailable)
            ));
            assert!(matches!(
                tokio::time::timeout(Duration::from_secs(10), active.read())
                    .await
                    .unwrap(),
                Err(kd_session::Error::Unavailable)
            ));
            until(|| !session.features().clipboard_enabled()).await;
            error(&mut events).await;
            let mut denied = session
                .features()
                .open_terminal(shell, 24, 80)
                .await
                .unwrap();
            assert!(matches!(
                denied.read().await,
                Err(kd_session::Error::Unavailable)
            ));
            let denied_files = session.features().files(local.clone()).await.unwrap();
            assert!(matches!(
                denied_files.list_remote("").await,
                Err(kd_session::Error::Unavailable)
            ));
            let mut tunnel_events = session.features().subscribe();
            let mut denied_socket = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            denied_socket.write_all(b"deny").await.unwrap();
            error(&mut tunnel_events).await;

            let second_clip: Arc<FakeClipboard> = Arc::default();
            console.login(next_root, second_clip.clone());
            let reopened = session.features().files(local).await.unwrap();
            assert_eq!(
                reopened.list_remote("").await.unwrap()[0].relative_path,
                "second.txt"
            );
            assert!(matches!(
                files.list_remote("").await,
                Err(kd_session::Error::Unavailable)
            ));
            session
                .features()
                .set_clipboard_enabled(true)
                .await
                .unwrap();
            until(|| second_clip.watchers.load(Ordering::SeqCst) > 0).await;
            // Reopen immediately after the controller sees retirement, while
            // the host may still be draining the old stream's close handshake.
            console.logout();
            let third_clip: Arc<FakeClipboard> = Arc::default();
            console.login(root, third_clip.clone());
            until(|| !session.features().clipboard_enabled()).await;
            session.features().set_clipboard_enabled(true).await.unwrap();
            until(|| third_clip.watchers.load(Ordering::SeqCst) > 0).await;
            third_clip.external(vec![ClipboardContent::Text("new login clipboard".into())], None);
            until(|| viewer_clip.contents() == vec![ClipboardContent::Text("new login clipboard".into())]).await;
            let mut chat = session.features().subscribe();
            session
                .features()
                .send_chat("session survived")
                .await
                .unwrap();
            tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    if let kd_core::FeatureEvent::Chat(text) = chat.recv().await.unwrap() {
                        assert_eq!(text, "session survived");
                        break;
                    }
                }
            })
            .await
            .unwrap();
            session.close().await.unwrap();
            host.stop().await.unwrap();
            console.logout();
        })
        .await;
}
