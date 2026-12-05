use super::*;
use crate::{ConnectConfig, Error, HostConfig, HostHandle, NodeConfig, Permission, RemoteSession};
use tempfile::TempDir;

const TEST_TIMEOUT: Duration = Duration::from_secs(20);

struct Desktops {
    data: TempDir,
    controller: Arc<Node>,
    device: Arc<Node>,
    a_host: HostHandle,
    b_host: HostHandle,
}

impl Desktops {
    async fn new() -> Self {
        let data = TempDir::new().unwrap();
        let node = |directory: &str| make_node(&data, directory);
        let controller = node("controller");
        let device = node("device");
        let a_host = controller
            .host(HostConfig {
                pattern: true,
                approval: Approval::Prompt,
                ..Default::default()
            })
            .await
            .unwrap();
        let b_host = device
            .host(HostConfig {
                pattern: true,
                approval: Approval::Auto,
                ..Default::default()
            })
            .await
            .unwrap();
        Self {
            data,
            controller,
            device,
            a_host,
            b_host,
        }
    }

    async fn original(&self) -> RemoteSession {
        self.open(vec![Permission::View]).await
    }

    async fn open(&self, permissions: Vec<Permission>) -> RemoteSession {
        self.controller
            .connect_direct(
                self.device.local_addr().unwrap(),
                Some(self.device.public_key()),
                ConnectConfig {
                    permissions,
                    switch_control: true,
                    ..Default::default()
                },
            )
            .await
            .unwrap()
    }

    async fn issue(&self, secret: &[u8; 32]) -> SwitchDestination {
        self.a_host
            .switch_issuer()
            .issue(hash(secret), self.device.public_key(), true)
            .await
            .unwrap()
    }
}

fn make_node(data: &TempDir, name: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(data.path().join(name)),
        server: Some(String::new()),
        listen: ([127, 0, 0, 1], 0).into(),
        ..Default::default()
    })
    .unwrap()
}

fn shortcut(destination: SwitchDestination, secret: [u8; 32]) -> SwitchTarget {
    SwitchTarget {
        route: ReverseRoute::Direct(([127, 0, 0, 1], destination.port.unwrap()).into()),
        host_key: PublicIdentity::from_bytes(destination.public_key).unwrap(),
        credential: Zeroizing::new(secret.to_vec()),
    }
}

async fn switch_event(events: &mut broadcast::Receiver<HostEvent>) -> SwitchEvent {
    loop {
        if let HostEvent::ControlSwitch(event) = events.recv().await.unwrap() {
            return event;
        }
    }
}

async fn local(test: impl Future<Output = ()>) {
    tokio::task::LocalSet::new()
        .run_until(tokio::time::timeout(TEST_TIMEOUT, test))
        .await
        .unwrap();
}

#[tokio::test]
async fn reverse_session_uses_the_expected_grants_and_closes_the_original_on_both_ends() {
    local(async {
        let pair = Desktops::new().await;
        let responder = pair.b_host.switch_responder();
        responder.set_available(true);
        let mut a_events = pair.a_host.subscribe();
        let mut b_events = pair.b_host.subscribe();
        let old = pair.original().await;
        let issuer = pair.a_host.switch_issuer();
        let requested = std::cell::RefCell::new(Vec::new());
        let switch = old.switch_initiator().unwrap();
        let (result, new) = tokio::join!(
            switch.request(&issuer, |event| requested.borrow_mut().push(event.state)),
            async {
                let incoming = switch_event(&mut b_events).await;
                assert!(matches!(incoming.state, SwitchState::Incoming { .. }));
                assert_eq!(incoming.session_id, old.session_id());
                responder.answer(&incoming.session_id, incoming.request_id, true).unwrap();
                let connecting = switch_event(&mut b_events).await;
                assert!(matches!(connecting.state, SwitchState::Connecting));
                let target = responder.take_target(&incoming.session_id, incoming.request_id).unwrap();
                assert!(responder.take_target(&incoming.session_id, incoming.request_id).is_err());
                let new = pair.device.connect_switch(target).await.unwrap();
                assert_eq!(new.permissions(), SWITCH_PERMISSIONS);
                responder.connected(&incoming.session_id, incoming.request_id, Ok(new.session_id().into())).unwrap();
                assert!(matches!(switch_event(&mut b_events).await.state, SwitchState::Completed { new_session_id } if new_session_id == new.session_id()));
                new
            },
        );
        result.unwrap();
        assert!(matches!(requested.into_inner().as_slice(), [
            SwitchState::Requested, SwitchState::Connecting, SwitchState::Completed { new_session_id },
        ] if new_session_id == new.session_id()));
        loop {
            match a_events.recv().await.unwrap() {
                HostEvent::SessionStarted { session_id, permissions, peer, .. } => {
                    assert_eq!(session_id, new.session_id());
                    assert_eq!(peer.fingerprint, pair.device.fingerprint());
                    assert_eq!(permissions, SWITCH_PERMISSIONS);
                    break;
                }
                HostEvent::ConnectionRequest(_) => panic!("a reverse grant requested local approval"),
                _ => {},
            }
        }
        assert_eq!(old.wait_closed().await, "Closed(Normal)");
        loop {
            if let HostEvent::SessionEnded { session_id, reason_code, .. } = b_events.recv().await.unwrap() {
                assert_eq!(session_id, old.session_id());
                assert_eq!(reason_code, "normal");
                break;
            }
        }
    }).await;
}

#[tokio::test]
async fn denial_failed_dial_and_unproven_replacement_preserve_the_same_original_session() {
    local(async {
        let pair = Desktops::new().await;
        let responder = pair.b_host.switch_responder();
        responder.set_available(true);
        let mut b_events = pair.b_host.subscribe();
        let mut old = pair.original().await;
        let switch = old.switch_initiator().unwrap();
        let issuer = pair.a_host.switch_issuer();
        let old_id = old.session_id().to_owned();
        for expected in [
            SwitchError::Declined,
            SwitchError::ConnectionFailed,
            SwitchError::CredentialRejected,
        ] {
            let (error, peer) = tokio::join!(switch.request(&issuer, |_| {}), async {
                let incoming = switch_event(&mut b_events).await;
                assert_eq!(incoming.session_id, old_id);
                let accept = expected != SwitchError::Declined;
                responder
                    .answer(&old_id, incoming.request_id, accept)
                    .unwrap();
                if accept {
                    let connecting = switch_event(&mut b_events).await;
                    assert!(matches!(connecting.state, SwitchState::Connecting));
                    responder.take_target(&old_id, incoming.request_id).unwrap();
                    let result = if expected == SwitchError::ConnectionFailed {
                        Err(expected)
                    } else {
                        Ok("unrelated-session".into())
                    };
                    responder
                        .connected(&old_id, incoming.request_id, result)
                        .unwrap();
                }
                switch_event(&mut b_events).await
            },);
            assert_eq!(error, Err(expected));
            assert!(matches!(peer.state, SwitchState::Failed { reason } if reason == expected));
            assert!(old.next_frame().await.is_some());
            assert_eq!(old.session_id(), old_id);
        }
    })
    .await;
}

#[tokio::test]
async fn feature_requires_an_attached_desktop_at_negotiation_and_at_request_time() {
    local(async {
        let pair = Desktops::new().await;
        assert!(pair.original().await.switch_initiator().is_none());
        let responder = pair.b_host.switch_responder();
        responder.set_available(true);
        let mut original = pair.original().await;
        let switch = original.switch_initiator().unwrap();
        responder.set_available(false);
        assert_eq!(
            switch.request(&pair.a_host.switch_issuer(), |_| {}).await,
            Err(SwitchError::Unavailable)
        );
        assert!(original.next_frame().await.is_some());
    })
    .await;
}

#[tokio::test]
async fn a_switch_requires_control_at_request_and_when_the_host_approves() {
    local(async {
        let pair = Desktops::new().await;
        let responder = pair.b_host.switch_responder();
        responder.set_available(true);
        let mut events = pair.b_host.subscribe();
        let grants = [Permission::View, Permission::Input];
        let original = pair.open(grants.to_vec()).await;
        let other = pair.open(grants.to_vec()).await;
        let collaboration = pair.b_host.collaboration();
        let mut changes = collaboration.changes();
        let mut desktops = changes.latest();
        while desktops
            .first()
            .is_none_or(|desktop| desktop.sessions.len() != 2)
        {
            desktops = changes.changed().await.unwrap();
        }
        let participant = |session: &RemoteSession| {
            desktops[0]
                .sessions
                .iter()
                .find_map(|(id, session_id)| (session_id == session.session_id()).then_some(*id))
                .unwrap()
        };
        let transfer =
            |id| collaboration.control(0, kd_session::runtime::HostControl::Transfer(id));
        transfer(participant(&other)).await.unwrap();
        let switch = original.switch_initiator().unwrap();
        let issuer = pair.a_host.switch_issuer();
        assert_eq!(
            switch.request(&issuer, |_| {}).await,
            Err(SwitchError::ControlRequired)
        );
        assert!(matches!(
            switch_event(&mut events).await.state,
            SwitchState::Failed {
                reason: SwitchError::ControlRequired
            }
        ));

        transfer(participant(&original)).await.unwrap();
        let (outcome, ()) = tokio::join!(switch.request(&issuer, |_| {}), async {
            let incoming = switch_event(&mut events).await;
            assert!(matches!(incoming.state, SwitchState::Incoming { .. }));
            transfer(participant(&other)).await.unwrap();
            responder
                .answer(original.session_id(), incoming.request_id, true)
                .unwrap();
        });
        assert_eq!(outcome, Err(SwitchError::ControlRequired));
    })
    .await;
}

#[tokio::test]
async fn wrong_noise_identity_and_replay_are_rejected_by_the_live_host() {
    local(async {
        let pair = Desktops::new().await;
        let wrong_device = make_node(&pair.data, "different-device");
        let secret = [67; 32];
        let destination = pair.issue(&secret).await;
        let use_credential = |node: Arc<Node>| {
            let target = shortcut(destination.clone(), secret);
            async move { node.connect_switch(target).await }
        };
        let rejected = |result| {
            assert!(matches!(
                result,
                Err(Error::Session(kd_session::Error::Authentication(
                    wire::AuthStatus::InvalidCredentials
                )))
            ))
        };
        rejected(use_credential(wrong_device).await);
        let session = use_credential(pair.device.clone()).await.unwrap();
        assert_eq!(session.permissions(), SWITCH_PERMISSIONS);
        rejected(use_credential(pair.device.clone()).await);
        pair.a_host
            .switch_issuer()
            .commit(hash(&secret), session.session_id())
            .await
            .unwrap();
        rejected(use_credential(pair.device.clone()).await);
    })
    .await;
}

#[tokio::test]
async fn expired_reverse_credential_cannot_authenticate() {
    local(async {
        let pair = Desktops::new().await;
        let secret = [101; 32];
        let destination = pair.issue(&secret).await;
        pair.a_host
            .switch_issuer()
            .tickets
            .0
            .lock()
            .unwrap()
            .get_mut(&hash(&secret))
            .unwrap()
            .deadline = Instant::now();
        let result = pair
            .device
            .connect_switch(shortcut(destination, secret))
            .await;
        assert!(matches!(
            result,
            Err(Error::Session(kd_session::Error::Authentication(
                wire::AuthStatus::TimedOut
            )))
        ));
    })
    .await;
}

#[tokio::test(start_paused = true)]
async fn credentials_expire_at_sixty_seconds_and_concurrent_claims_are_serialized() {
    let pair = [
        kd_crypto::DeviceIdentity::from_seed([1; 32]).public_identity(),
        kd_crypto::DeviceIdentity::from_seed([2; 32]).public_identity(),
    ];
    let tickets = Arc::new(Tickets::default());
    let token = [40; 32];
    tickets.issue(hash(&token), pair[0], Some(7)).unwrap();
    let claim = || Claim {
        session_id: "example".into(),
        started: false,
        end: watch::channel(SessionEnd::Open).1,
        abort: watch::channel(false).0,
    };
    tokio::time::advance(Duration::from_secs(59)).await;
    assert_eq!(
        tickets.redeem(&token, pair[1], Some(7), claim()),
        Err(SwitchError::CredentialRejected)
    );
    assert_eq!(
        tickets.redeem(&token, pair[0], Some(8), claim()),
        Err(SwitchError::CredentialRejected)
    );
    let first = tickets.clone();
    let second = tickets.clone();
    let (one, two) = tokio::join!(
        tokio::spawn(async move { first.redeem(&token, pair[0], Some(7), claim()) }),
        tokio::spawn(async move { second.redeem(&token, pair[0], Some(7), claim()) }),
    );
    assert_ne!(one.unwrap().is_ok(), two.unwrap().is_ok());
    let unattended = [41; 32];
    tickets.issue(hash(&unattended), pair[0], None).unwrap();
    tokio::time::advance(Duration::from_secs(60)).await;
    assert_eq!(
        tickets.redeem(&unattended, pair[0], None, claim()),
        Err(SwitchError::CredentialExpired)
    );
}

#[tokio::test]
async fn registered_reverse_session_can_be_handed_off_without_the_service_private_key() {
    local(async {
        let data = TempDir::new().unwrap();
        let server = kd_server::start(kd_server::Config {
            data_dir: data.path().join("server"),
            http_listen: ([127, 0, 0, 1], 0).into(),
            quic_listen: Some(([127, 0, 0, 1], 0).into()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        })
        .await
        .unwrap();
        let registered = |name: &str| {
            Node::new(NodeConfig {
                data_dir: Some(data.path().join(name)),
                listen: ([127, 0, 0, 1], 0).into(),
                server: Some(format!("http://{}", server.http_addr)),
                server_key: Some(server.public_key().to_bytes()),
                ..Default::default()
            })
            .unwrap()
        };
        let controller = registered("controller");
        let service = registered("service");
        let desktop = make_node(&data, "desktop");
        let a = controller
            .host(HostConfig {
                id: Some("example-a".into()),
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let b = service
            .host(HostConfig {
                id: Some("example-b".into()),
                pattern: true,
                approval: Approval::Auto,
                ..Default::default()
            })
            .await
            .unwrap();

        let responder = b.switch_responder();
        responder.set_available(true);
        let mut events = b.subscribe();
        let original = controller
            .connect(
                "example-b",
                ConnectConfig {
                    switch_control: true,
                    path: crate::ConnectionPath::RelayOnly,
                    permissions: vec![Permission::View],
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let issuer = a.switch_issuer();
        let switch = original.switch_initiator().unwrap();
        let (result, next) = tokio::join!(switch.request(&issuer, |_| {}), async {
            let incoming = switch_event(&mut events).await;
            let (session, id) = (&incoming.session_id, incoming.request_id);
            responder.answer(session, id, true).unwrap();
            let connecting = switch_event(&mut events).await;
            assert!(matches!(connecting.state, SwitchState::Connecting));
            let target = responder.take_target(session, id).unwrap();
            let desktop_endpoint = SwitchEndpoint::new().unwrap();
            let desktop_address = desktop_endpoint.address().unwrap();
            let service_endpoint = SwitchEndpoint::new().unwrap();
            let service_address = service_endpoint.address().unwrap();
            let service = service.clone();
            let relay = tokio::task::spawn_local(async move {
                service_endpoint
                    .serve(desktop_address, &service, target)
                    .await
                    .unwrap();
            });
            let next = desktop
                .adopt_switch(desktop_endpoint, service_address)
                .await
                .unwrap();
            responder
                .connected(session, id, Ok(next.session_id().into()))
                .unwrap();
            assert!(matches!(
                switch_event(&mut events).await.state,
                SwitchState::Completed { .. }
            ));
            (next, relay)
        });
        result.unwrap();
        let (mut next, relay) = next;
        assert_eq!(next.peer().id, "example-a");
        assert_eq!(next.permissions(), SWITCH_PERMISSIONS);
        assert!(next.server_session_id().is_some());
        assert_eq!(original.wait_closed().await, "Closed(Normal)");
        next.close().await.unwrap();
        relay.await.unwrap();
    })
    .await;
}
