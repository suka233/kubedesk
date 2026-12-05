#![cfg(feature = "assist")]

use kd_sdk::{
    Approval, ConnectDelegate, ConnectOptions, HostOptions, KubeDesk, PeerInfo, Permission,
    PowerAction, PrivacyGuard, SystemBackend,
};
use std::{
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

struct Reboot(tokio::sync::mpsc::UnboundedSender<()>);
impl SystemBackend for Reboot {
    fn power(&self, action: PowerAction) -> kd_assist::Result<()> {
        assert_eq!(action, PowerAction::Restart);
        self.0.send(()).unwrap();
        Ok(())
    }
    fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn PrivacyGuard>> {
        Err(kd_assist::Error::Unsupported("test has no desktop"))
    }
    fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
        Ok(Vec::new())
    }
}
struct Ui(Arc<AtomicUsize>);
impl ConnectDelegate for Ui {
    fn show_sas(&self, _: &PeerInfo) {}
    fn waiting_restart(&self) {
        self.0.fetch_add(1, Ordering::SeqCst);
    }
}
#[test]
fn restart_waits_for_service_reregistration_and_reauthenticates_the_same_identity() {
    kd_sdk::run(async {
        for direct in [false, true] {
            let root = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let address = format!("http://{}", server.http_addr);
            let host_desk = KubeDesk::builder()
                .data_dir(root.path().join("host"))
                .server(&address)
                .build()
                .unwrap();
            let viewer = KubeDesk::builder()
                .data_dir(root.path().join("viewer"))
                .server(&address)
                .build()
                .unwrap();
            let (reboot, mut requested) = tokio::sync::mpsc::unbounded_channel();
            let system = Arc::new(Reboot(reboot));
            let options = || HostOptions {
                id: Some("device-restart".into()),
                pattern: true,
                approval: Approval::Auto,
                assistance: kd_sdk::AssistanceOptions {
                    system: system.clone(),
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut host = host_desk.host(options()).await.unwrap();
            let waiting = Arc::new(AtomicUsize::new(0));
            let connect = || ConnectOptions {
                permissions: vec![
                    Permission::Restart,
                    Permission::Chat,
                    #[cfg(feature = "input")]
                    Permission::Input,
                    #[cfg(feature = "screen")]
                    Permission::View,
                ],
                #[cfg(all(feature = "recording", feature = "screen"))]
                recording: Some(root.path().join("session.capture")),
                delegate: Some(Rc::new(Ui(waiting.clone()))),
                ..Default::default()
            };
            let mut session = viewer.connect("device-restart", connect()).await.unwrap();
            #[cfg(all(feature = "recording", feature = "screen"))]
            tokio::time::timeout(Duration::from_secs(5), session.next_frame())
                .await
                .unwrap()
                .unwrap();
            let key = session.peer().public_key;
            let old_id = session.session_id().to_owned();
            let target = if direct {
                kd_sdk::ReconnectTarget::Direct(std::net::SocketAddr::from((
                    [127, 0, 0, 1],
                    host_desk.local_addr().unwrap().port(),
                )))
            } else {
                kd_sdk::ReconnectTarget::DeviceId("device-restart".into())
            };
            let timeout = Duration::from_secs(30);
            let expected = if cfg!(all(feature = "screen", feature = "input")) && !direct {
                let before = session.features().power_impact(PowerAction::Restart).await.unwrap();
                let spectator = KubeDesk::builder().data_dir(root.path().join("spectator"))
                    .server(&address).build().unwrap();
                let spectator = spectator.connect("device-restart", ConnectOptions {
                    permissions: vec![Permission::View],
                    ..Default::default()
                }).await.unwrap();
                let collaboration = session.collaboration().unwrap();
                let mut presence = collaboration.changes();
                let mut state = presence.latest();
                while state.participants.len() < 3 {
                    state = presence.changed().await.unwrap();
                }
                collaboration.request_control().await.unwrap();
                assert!(matches!(
                    viewer.confirmed_restart_and_reconnect_to(&mut session, &target, connect(), timeout, before).await,
                    Err(kd_sdk::Error::Operation(error))
                        if matches!(error.downcast_ref(), Some(kd_sdk::FeatureError::ConfirmationChanged)),
                ));
                assert!(requested.try_recv().is_err());
                assert_eq!(waiting.load(Ordering::SeqCst), 0);
                let expected = session.features().power_impact(PowerAction::Restart).await.unwrap();
                assert_eq!(expected, 1);
                Some((expected, spectator))
            } else {
                None
            };
            let reconnect = async {
                match &expected {
                    Some((others, _)) => viewer.confirmed_restart_and_reconnect_to(
                        &mut session, &target, connect(), timeout, *others,
                    ).await,
                    None => viewer.restart_and_reconnect_to(
                        &mut session, &target, connect(), timeout,
                    ).await,
                }
            };
            let service = async {
                requested.recv().await.unwrap();
                // Model a real shutdown grace period after the native operation was accepted.
                tokio::time::sleep(Duration::from_millis(100)).await;
                host.stop().await.unwrap();
                tokio::time::sleep(Duration::from_millis(200)).await;
                host_desk.host(options()).await.unwrap()
            };
            let (next, mut restarted_host) = tokio::join!(reconnect, service);
            let mut next = next.unwrap();
            assert_eq!(next.peer().public_key, key);
            assert_ne!(next.session_id(), old_id);
            assert_eq!(next.peer().sas.len(), 6);
            assert_eq!(waiting.load(Ordering::SeqCst), 1);
            next.send_chat("after restart").await.unwrap();
            assert_eq!(next.recv_chat().await.unwrap(), "after restart");
            #[cfg(all(feature = "recording", feature = "screen"))]
            {
                let before = session.recorded_paths();
                assert_eq!(before.len(), 1);
                assert!(before[0].is_file());
                let path = next.recording_path().unwrap();
                let extension = path.extension().unwrap().to_str().unwrap();
                assert!(matches!(extension, "webm" | "mp4"));
                assert_eq!(
                    path,
                    root.path()
                        .join(format!("session.reconnected-{old_id}.{extension}"))
                );
                tokio::time::timeout(Duration::from_secs(5), next.next_frame())
                    .await
                    .unwrap()
                    .unwrap();
                assert!(path.is_file());
            }
            next.close().await.unwrap();
            restarted_host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }
    })
    .unwrap();
}
