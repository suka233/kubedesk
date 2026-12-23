#![cfg(feature = "assist")]

use kd_sdk::{
    Approval, ApprovalMode, ConnectOptions, HostEvent, HostHandle, HostOptions, KubeDesk,
    Permission, ReconnectTarget, RemoteSession,
};
use std::{path::Path, sync::mpsc, thread::JoinHandle, time::Duration};

const DEVICE: &str = "device-resume";
const FIXED: &str = "test fixed passphrase";

#[derive(Clone)]
enum Access {
    Approval,
    Password(String),
    SavedPassword,
}

fn options(password: Option<String>) -> ConnectOptions {
    ConnectOptions {
        permissions: vec![Permission::View, Permission::Chat],
        password,
        ..Default::default()
    }
}

/// A controller with a runtime and thread of its own. While the thread is blocked nothing in it
/// runs, neither timers nor sockets, just like an application suspended by the phone.
struct Controller {
    connected: tokio::sync::oneshot::Receiver<()>,
    wake: mpsc::Sender<()>,
    thread: JoinHandle<Result<Vec<Permission>, String>>,
}

impl Controller {
    fn start(root: &Path, server: &str, name: &str, access: Access) -> Self {
        let directory = root.join(name);
        let server = server.to_owned();
        let (ready, connected) = tokio::sync::oneshot::channel();
        let (wake, suspended) = mpsc::channel();
        let thread = std::thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            tokio::task::LocalSet::new().block_on(&runtime, async {
                let desk = KubeDesk::builder()
                    .data_dir(directory)
                    .server(server)
                    .build()
                    .unwrap();
                let (password, remember) = match access {
                    Access::Approval => (None, false),
                    Access::Password(password) => (Some(password), false),
                    Access::SavedPassword => (Some(FIXED.to_owned()), true),
                };
                let mut session = desk
                    .connect_with_saved_password(DEVICE, options(password), remember)
                    .await
                    .unwrap();
                assert_eq!(session.password_saved(), remember);
                chat(&mut session, "before").await;
                ready.send(()).unwrap();
                suspended.recv().unwrap();
                tokio::time::timeout(Duration::from_secs(10), session.wait_closed())
                    .await
                    .expect("the lost session never ended");
                assert!(session.connection_lost());
                let target = ReconnectTarget::DeviceId(DEVICE.into());
                match desk
                    .reconnect_lost_session(&session, &target, options(None))
                    .await
                {
                    Ok(mut next) => {
                        assert_eq!(next.peer().public_key, session.peer().public_key);
                        chat(&mut next, "after").await;
                        let permissions = next.permissions();
                        next.close().await.unwrap();
                        Ok(permissions)
                    }
                    Err(error) => Err(error.to_string()),
                }
            })
        });
        Self {
            connected,
            wake,
            thread,
        }
    }
}

async fn chat(session: &mut RemoteSession, text: &str) {
    session.send_chat(text).await.unwrap();
    assert_eq!(session.recv_chat().await.unwrap(), text);
}

/// Answers approval requests until `done` finishes. Returns how many there were and the last
/// session that started.
async fn approving(host: &mut HostHandle, done: impl Future<Output = ()>) -> (usize, String) {
    let mut requests = 0;
    let mut started = String::new();
    tokio::pin!(done);
    loop {
        tokio::select! {
            () = &mut done => return (requests, started),
            event = host.next_event() => match event.unwrap() {
                HostEvent::ConnectionRequest(request) => {
                    requests += 1;
                    assert!(host.approve(request.request_id, true));
                }
                HostEvent::SessionStarted { session_id, .. } => started = session_id,
                _ => {}
            },
        }
    }
}

async fn ended(host: &mut HostHandle, sessions: usize) {
    for _ in 0..sessions {
        while !matches!(
            host.next_event().await.unwrap(),
            HostEvent::SessionEnded { .. }
        ) {}
    }
}

#[test]
fn a_controller_suspended_past_the_recovery_window_returns_without_signing_in_again() {
    kd_sdk::run(async {
        let root = tempfile::tempdir().unwrap();
        let mut config = kd_server::Config {
            data_dir: root.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        let server = kd_server::start(config.clone()).await.unwrap();
        config.http_listen = server.http_addr;
        let address = format!("http://{}", server.http_addr);
        let device = KubeDesk::builder()
            .data_dir(root.path().join("host"))
            .server(&address)
            .build()
            .unwrap();
        let mut host = device
            .host(HostOptions {
                id: Some(DEVICE.into()),
                password: Some(FIXED.into()),
                one_time: true,
                approval: Approval::Mode(ApprovalMode::PasswordDirect),
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let one_time = host.refresh_one_time_password().unwrap();
        let continued = Ok(vec![Permission::View, Permission::Chat]);
        let mut controllers = Vec::new();
        let mut last_session = String::new();
        for (name, access, expected) in [
            (
                "one-time password",
                Access::Password(one_time),
                continued.clone(),
            ),
            (
                "fixed password",
                Access::Password(FIXED.into()),
                continued.clone(),
            ),
            ("local approval", Access::Approval, continued),
            // Not even a saved password brings back what the device ended on purpose.
            (
                "disconnected",
                Access::SavedPassword,
                Err("the session cannot be reopened: disconnected_by_host".into()),
            ),
        ] {
            let mut controller = Controller::start(root.path(), &address, name, access);
            (_, last_session) = approving(&mut host, async {
                (&mut controller.connected).await.unwrap()
            })
            .await;
            controllers.push((name, controller, expected));
        }

        // Heartbeats stop, the path is given up and the recovery window passes. Before that
        // someone at the device disconnects one controller, which cannot hear of it.
        tokio::time::sleep(Duration::from_secs(25)).await;
        assert!(host.disconnect_session(&last_session));
        tokio::time::timeout(Duration::from_secs(60), ended(&mut host, controllers.len()))
            .await
            .expect("the device kept the abandoned sessions");

        // The first attempts of the returning controllers find no server.
        server.shutdown().await.unwrap();
        for (_, controller, _) in &controllers {
            controller.wake.send(()).unwrap();
        }
        tokio::time::sleep(Duration::from_secs(4)).await;
        let server = kd_server::start(config).await.unwrap();
        let mut outcomes = Vec::new();
        for (name, controller, expected) in controllers {
            let finished = async {
                while !controller.thread.is_finished() {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            };
            let (requests, _) = approving(&mut host, finished).await;
            let outcome = controller.thread.join().unwrap();
            eprintln!("{name}: {outcome:?}, {requests} approval requests");
            outcomes.push((name, outcome, expected, requests));
        }
        for (name, outcome, expected, requests) in outcomes {
            assert_eq!(outcome, expected, "{name}");
            assert_eq!(requests, 0, "{name}");
        }
        host.stop().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .unwrap();
}
