use super::{Endpoint, Handler, Operation};
use crate::user_resources::Server;
use kd_assist::annotation::{Overlay, Update};
use kd_core::{
    AnnotationHost, AnnotationPoint, AnnotationStyle, AnnotationTool, Approval, ApprovalRequest,
    ConnectConfig, HostConfig, HostEvent, HostPolicy, Node, NodeConfig, Permission, RemoteSession,
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind, WindowsSessionProvider,
    internal::kd_session::{
        self,
        runtime::{FeatureAvailability, FeatureLease, WindowsDesktop},
    },
};
use std::{
    io,
    net::SocketAddr,
    path::PathBuf,
    rc::Rc,
    sync::{Arc, Weak, mpsc},
    thread,
    time::Duration,
};
use tokio::{
    runtime::Builder,
    sync::{broadcast, oneshot, watch},
    task::LocalSet,
    time::{sleep, timeout},
};

const WAIT: Duration = Duration::from_secs(10);
const PERMISSIONS: [Permission; 2] = [Permission::View, Permission::Input];

struct RecordedOverlay(watch::Sender<Vec<Update>>);

impl Overlay for RecordedOverlay {
    fn apply(&self, update: Update) -> kd_assist::Result<()> {
        self.0.send_modify(|updates| updates.push(update));
        Ok(())
    }
}

struct UserWorker(Arc<Server>);

#[async_trait::async_trait]
impl Handler for UserWorker {
    async fn handle(
        &self,
        peer: Weak<Endpoint>,
        operation: Operation,
        blob: Vec<u8>,
    ) -> io::Result<Vec<u8>> {
        // Exercise the time between sending an update and receiving the helper's reply.
        if matches!(
            &operation,
            Operation::Annotation(Update::Start { .. } | Update::Remove { .. })
        ) {
            sleep(Duration::from_millis(50)).await;
        }
        self.0.handle(peer, operation, blob).await
    }
}

struct SelectedDesktop(Arc<Endpoint>);

impl Overlay for SelectedDesktop {
    fn apply(&self, update: Update) -> kd_assist::Result<()> {
        Ok(self.0.annotation(update)?)
    }
}

#[async_trait::async_trait]
impl FeatureAvailability for SelectedDesktop {
    async fn acquire(&self) -> kd_session::Result<FeatureLease> {
        Err(kd_session::Error::Unavailable)
    }
}

#[async_trait::async_trait(?Send)]
impl WindowsSessionProvider for SelectedDesktop {
    fn candidates(&self) -> kd_session::Result<Vec<WindowsSessionCandidate>> {
        Ok(vec![WindowsSessionCandidate {
            id: 1,
            key: 1,
            username: "EXAMPLE\\user".into(),
            logon_time_ms: Some(1),
            kind: WindowsSessionKind::Console as i32,
            connection: WindowsSessionConnection::Active as i32,
        }])
    }

    async fn confirm(&self, _: &WindowsSessionCandidate, _: ApprovalRequest) -> bool {
        true
    }

    async fn resources(
        &self,
        _: &WindowsSessionCandidate,
        _: &str,
        _: broadcast::Sender<HostEvent>,
    ) -> kd_session::Result<WindowsDesktop> {
        let user = Arc::new(Self(self.0.clone()));
        Ok(WindowsDesktop {
            local_input: None,
            resources: kd_core::pattern_resources().unwrap(),
            annotation: Some(user.clone()),
            user,
            audio: Arc::new(kd_core::NativeAudio),
            system: Arc::new(kd_core::NativeSystem),
            workspace: None,
        })
    }
}

fn node(path: PathBuf, service: bool) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(path),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        service,
        ..Default::default()
    })
    .unwrap()
}

async fn connect(
    viewer: &Arc<Node>,
    address: SocketAddr,
    key: [u8; 32],
    permissions: Vec<Permission>,
) -> RemoteSession {
    timeout(WAIT, async {
        let session = viewer
            .connect_direct(
                address,
                Some(key),
                ConnectConfig {
                    permissions,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        // The viewer opens this channel even in a regular desktop session with no strokes.
        let mut status = session.features().annotation().unwrap().status();
        assert!(
            status
                .wait_for(|status| status.available)
                .await
                .unwrap()
                .ink_in_video
        );
        session
    })
    .await
    .expect("service did not attach the desktop in time")
}

async fn ended(events: &mut broadcast::Receiver<HostEvent>, id: &str, reason: &str) {
    timeout(WAIT, async {
        loop {
            if let HostEvent::SessionEnded {
                session_id,
                reason_code,
                ..
            } = events.recv().await.unwrap()
            {
                assert_eq!(session_id, id);
                assert_eq!(reason_code, reason);
                return;
            }
        }
    })
    .await
    .expect("service did not finish the session in time");
}

#[tokio::test]
async fn service_retires_three_normal_sessions_and_stops_with_a_fourth() {
    let directory = tempfile::tempdir().unwrap();
    let service_dir = directory.path().join("service");
    let (ready, started) = mpsc::sync_channel(1);
    let (stop, stopping) = oneshot::channel();
    let (stopped, shutdown) = oneshot::channel();
    let (updates, mut ink) = watch::channel(Vec::new());
    // Use the service's LocalSet/pool split. Keep the controller and its
    // deadlines on a separate runtime so a deadlocked service fails the test.
    let service = thread::spawn(move || {
        let runtime = Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        LocalSet::new().block_on(&runtime, async {
            let device = node(service_dir, true);
            let (service, worker) = tokio::io::duplex(4096);
            let peer = Endpoint::start(service, Server::new(false));
            let user = Server::with_annotation(Arc::new(RecordedOverlay(updates)));
            let _worker = Endpoint::start(worker, Arc::new(UserWorker(user)));
            let host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(Rc::new(SelectedDesktop(peer))),
                    assistance: kd_core::AssistanceOptions {
                        annotation: Some(AnnotationHost::for_windows_sessions()),
                        ..Default::default()
                    },
                    policy: HostPolicy {
                        permissions: [Permission::View, Permission::Input, Permission::Annotation]
                            .to_vec(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            ready
                .send((
                    device.local_addr().unwrap(),
                    device.public_key(),
                    host.subscribe(),
                ))
                .unwrap();
            if stopping.await.is_ok() {
                host.shutdown().await.unwrap();
            }
        });
        drop(runtime);
        let _ = stopped.send(());
    });

    LocalSet::new()
        .run_until(async {
            let (address, key, mut events) = started.recv_timeout(WAIT).unwrap();
            let viewer = node(directory.path().join("controller"), false);
            for owner in 1..=3 {
                let mut session = connect(&viewer, address, key, PERMISSIONS.to_vec()).await;
                timeout(WAIT, session.next_frame()).await.unwrap().unwrap();
                timeout(WAIT, session.close()).await.unwrap().unwrap();
                ended(&mut events, session.session_id(), "normal").await;
                timeout(WAIT, ink.wait_for(|updates| {
                    updates.iter().any(|update| matches!(update, Update::Remove { owner: removed } if *removed == owner))
                }))
                .await
                .unwrap()
                .unwrap();
            }
            let fourth =
                connect(&viewer, address, key, vec![Permission::View, Permission::Annotation]).await;
            let whiteboard = fourth.features().annotation().unwrap();
            timeout(WAIT, async {
                let displays = fourth.displays().await.unwrap();
                let display = displays.displays.iter().find(|display| display.primary).unwrap().id;
                let first = AnnotationPoint { x: 0.1, y: 0.2 };
                let next = AnnotationPoint { x: 0.8, y: 0.9 };
                let mut status = whiteboard.status();
                let revision = status.borrow().revision;
                assert!(status.borrow().ink_in_video);
                whiteboard.start(display, AnnotationStyle {
                    tool: AnnotationTool::Pen,
                    rgba: 0xff0000ff,
                    width_px: 4.0,
                    fade_after_ms: 0,
                }, first).await.unwrap();
                whiteboard.points(vec![next]).await.unwrap();
                whiteboard.end().await.unwrap();
                assert!(matches!(whiteboard.clear().await, Err(kd_core::FeatureError::ControlRequired)));
                whiteboard.clear_mine().await.unwrap();
                {
                    let updates = ink.wait_for(|updates| matches!(updates.last(), Some(Update::Remove { owner: 4 }))).await.unwrap();
                    let [.., Update::Start { owner: 4, monitor, point, .. },
                        Update::Points { owner: 4, points }, Update::End { owner: 4 }, Update::Remove { owner: 4 }] =
                        updates.as_slice()
                    else {
                        panic!("unexpected overlay updates: {updates:?}");
                    };
                    assert_eq!(monitor.id, "pattern-display");
                    assert_eq!((monitor.width, monitor.height), (320, 180));
                    assert_eq!((point.x, point.y), (first.x, first.y));
                    assert_eq!(points.len(), 1);
                    assert_eq!((points[0].x, points[0].y), (next.x, next.y));
                }
                assert!(
                    status.wait_for(|status| status.available && status.revision > revision)
                        .await.unwrap().ink_in_video
                );
                whiteboard.close().await.unwrap();
                ink.wait_for(|updates| matches!(updates.last(), Some(Update::Remove { owner: 4 }))).await.unwrap();
            }).await.expect("annotation updates did not reach the helper in time");
            stop.send(()).unwrap();
            ended(&mut events, fourth.session_id(), "host_shutdown").await;
            timeout(WAIT, shutdown).await.expect("service did not stop in time").unwrap();
        })
        .await;
    service.join().unwrap();
}
