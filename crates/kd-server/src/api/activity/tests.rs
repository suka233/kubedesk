use super::*;
use crate::{Config, RunningServer};
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_proto::v1::{PeerRole, Platform};
use kd_rendezvous::{
    ControlConnection, Event, ServerPin, Transports, discover_with_pin,
    shutdown_control_connections,
};
use kd_transport::{Link, TransportKind, quic::QuicEndpoint};
use tokio::sync::broadcast;

struct RelaySession {
    server: RunningServer,
    device: ControlConnection,
    controller: ControlConnection,
    device_key: PublicIdentity,
    controller_key: PublicIdentity,
    id: String,
    device_relay: Box<dyn Link>,
    controller_relay: Box<dyn Link>,
    _directory: tempfile::TempDir,
}

impl RelaySession {
    async fn new() -> Self {
        let directory = tempfile::tempdir().unwrap();
        let config = Config {
            platform_token_file: None,
            ..platform_config(&directory)
        };
        Self::start(directory, config).await
    }

    async fn start(directory: tempfile::TempDir, config: Config) -> Self {
        let server = crate::start(config).await.unwrap();
        let device_key = Arc::new(DeviceIdentity::generate().unwrap());
        let controller_key = Arc::new(DeviceIdentity::generate().unwrap());
        let device = connect_control(&server, device_key.clone()).await;
        let controller = connect_control(&server, controller_key.clone()).await;
        let device_id = device
            .register(None, "Controlled", Platform::Linux, vec![])
            .await
            .unwrap();
        let plan = controller
            .connect_request(&device_id, vec![])
            .await
            .unwrap();
        let (device_relay, controller_relay) = tokio::join!(
            device.relay_bind(&plan.token, PeerRole::Device),
            controller.relay_bind(&plan.token, PeerRole::Controller),
        );
        Self {
            server,
            device,
            controller,
            device_key: device_key.public_identity(),
            controller_key: controller_key.public_identity(),
            id: plan.session_id,
            device_relay: device_relay.unwrap(),
            controller_relay: controller_relay.unwrap(),
            _directory: directory,
        }
    }

    async fn report_direct(&self, ended: bool, bytes: u64) {
        self.device
            .report_session(SessionReport {
                session_id: self.id.clone(),
                path: "direct".into(),
                ended,
                bytes,
                agent_action: None,
            })
            .await
            .unwrap();
    }

    async fn close_losing_relay(&self) {
        let mut ended = self.server.state.sessions.lock().await.links[&self.id]
            .ended
            .subscribe();
        self.controller_relay.close("candidate not selected");
        tokio::time::timeout(Duration::from_secs(3), ended.wait_for(|ended| *ended))
            .await
            .unwrap()
            .unwrap();
        // Acquiring the same lock also waits for relay accounting to finish.
        assert!(
            !self
                .server
                .state
                .sessions
                .lock()
                .await
                .links
                .contains_key(&self.id)
        );
    }

    async fn row(&self) -> SqliteRow {
        session_row(&self.server.state, &self.id).await
    }

    async fn end_reasons(&self) -> Vec<String> {
        end_reasons(&self.server.state, &self.id).await
    }
}

async fn connect_control(server: &RunningServer, key: Arc<DeviceIdentity>) -> ControlConnection {
    let (info, _) = discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap();
    ControlConnection::connect(info, key, Transports::websocket_only())
        .await
        .unwrap()
}

#[test]
fn normal_control_close_removes_online_registrations_for_its_runtime() {
    let runtime = || {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap()
    };
    let hosts = runtime();
    runtime().block_on(async {
        let directory = tempfile::tempdir().unwrap();
        let server = crate::start(Config {
            data_dir: directory.path().into(),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Config::default()
        })
        .await
        .unwrap();
        let (info, _) = discover_with_pin(
            &format!("http://{}", server.http_addr),
            &mut ServerPin::Manual(server.public_key()),
        )
        .await
        .unwrap();
        let other = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
        let other_id = other
            .register(None, "Other host", Platform::Linux, vec![])
            .await
            .unwrap();
        let devices = hosts
            .spawn(async move {
                let mut devices = Vec::new();
                for transport in [TransportKind::Quic, TransportKind::WebSocket] {
                    let key = Arc::new(DeviceIdentity::generate().unwrap());
                    let mut transports = Transports::websocket_only();
                    if transport == TransportKind::Quic {
                        transports.quic = Some(
                            QuicEndpoint::bind(
                                "127.0.0.1:0".parse().unwrap(),
                                *key.to_seed(),
                                Default::default(),
                            )
                            .unwrap(),
                        );
                        transports.websocket = false;
                    }
                    let device = ControlConnection::connect(info.clone(), key, transports)
                        .await
                        .unwrap();
                    assert_eq!(device.transport_kind(), Some(transport));
                    let id = device
                        .register(None, "Controlled", Platform::Linux, vec![])
                        .await
                        .unwrap();
                    devices.push((id, device));
                }
                devices
            })
            .await
            .unwrap();
        {
            let online = server.state.online.lock().await;
            assert!(devices.iter().all(|(id, _)| online.contains_key(id)));
        }
        let deadline = Instant::now() + Duration::from_secs(1);
        shutdown_control_connections(hosts.handle());
        tokio::time::timeout_at(deadline, async {
            loop {
                let online = server.state.online.lock().await;
                assert!(online.contains_key(&other_id));
                if devices.iter().all(|(id, _)| !online.contains_key(id)) {
                    break;
                }
                drop(online);
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("device still registered after normal close");
        assert_eq!(
            other
                .register(
                    Some(other_id.clone()),
                    "Other host",
                    Platform::Linux,
                    vec![]
                )
                .await
                .unwrap(),
            other_id
        );
        server.shutdown().await.unwrap();
    });
}

async fn session_row(state: &State, id: &str) -> SqliteRow {
    sqlx::query(
        "SELECT path, confirmed, ended_at, bytes, device_connection FROM sessions WHERE id = ?",
    )
    .bind(id)
    .fetch_one(&state.store.pool)
    .await
    .unwrap()
}

async fn end_reasons(state: &State, id: &str) -> Vec<String> {
    sqlx::query_scalar(
        "SELECT json_extract(detail, '$.reason') FROM audit_events
         WHERE type = 'session_end' AND json_extract(detail, '$.session_id') = ? ORDER BY at",
    )
    .bind(id)
    .fetch_all(&state.store.pool)
    .await
    .unwrap()
}

async fn platform_end_causes(state: &State, id: &str) -> Vec<String> {
    sqlx::query_scalar(
        "SELECT json_extract(detail, '$.terminated_by') FROM platform_events
         WHERE type = 'session.end' AND json_extract(detail, '$.session_id') = ? ORDER BY seq",
    )
    .bind(id)
    .fetch_all(&state.store.pool)
    .await
    .unwrap()
}

async fn drop_control(state: &State, control: &ControlConnection) {
    let id = control.registration().unwrap().id;
    let link = state.online.lock().await[&id].link.clone();
    control.disconnect();
    link.close("control connection closed for test");
    tokio::time::timeout(Duration::from_secs(5), async {
        while state.online.lock().await.contains_key(&id) {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    // Session cleanup can continue after the device is offline.
    let _sessions = state.sessions.lock().await;
}

async fn confirmed_direct(device: &ControlConnection, controller: &ControlConnection) -> String {
    let target = device.registration().unwrap().id;
    let id = controller
        .connect_request(target, vec![])
        .await
        .unwrap()
        .session_id;
    device
        .report_session(SessionReport {
            session_id: id.clone(),
            path: "direct".into(),
            ..Default::default()
        })
        .await
        .unwrap();
    id
}

fn platform_config(directory: &tempfile::TempDir) -> Config {
    let token = directory.path().join("platform-token");
    std::fs::write(&token, "example-platform-token").unwrap();
    Config {
        data_dir: directory.path().into(),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        platform_token_file: Some(token),
        ..Config::default()
    }
}

#[tokio::test]
async fn control_disconnect_preserves_confirmed_sessions_and_relay_traffic_until_expiration() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let session = RelaySession::new().await;
    let state = &session.server.state;
    let direct = confirmed_direct(&session.device, &session.controller).await;
    let target = session.device.registration().unwrap().id;
    let unconfirmed = session
        .controller
        .connect_request(target, vec![])
        .await
        .unwrap()
        .session_id;

    drop_control(state, &session.controller).await;
    assert!(state.sessions.lock().await.pending.is_empty());
    assert_eq!(
        end_reasons(state, &unconfirmed).await,
        ["control_disconnected"]
    );
    for id in [&session.id, &direct] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_none()
        );
    }

    let controller = connect_control(
        &session.server,
        Arc::new(DeviceIdentity::generate().unwrap()),
    )
    .await;
    let target = session.device.registration().unwrap().id;
    let unconfirmed = controller
        .connect_request(target, vec![])
        .await
        .unwrap()
        .session_id;
    let before = Instant::now();
    drop_control(state, &session.device).await;
    assert_eq!(
        end_reasons(state, &unconfirmed).await,
        ["control_disconnected"]
    );
    let deadline = {
        let sessions = state.sessions.lock().await;
        assert_eq!(sessions.pending.len(), 2);
        assert!(sessions.links.contains_key(&session.id));
        assert_eq!(
            sessions.pending[&direct].deadline,
            sessions.pending[&session.id].deadline
        );
        sessions.pending[&session.id].deadline
    };
    assert!(deadline >= before + RECONCILIATION_GRACE);
    assert!(deadline <= Instant::now() + RECONCILIATION_GRACE);
    expire_sessions(state, deadline - Duration::from_millis(1))
        .await
        .unwrap();
    for id in [&session.id, &direct] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_none()
        );
        assert!(end_reasons(state, id).await.is_empty());
    }

    tokio::time::timeout(Duration::from_secs(5), async {
        let (mut send, mut recv) = session.controller_relay.open_stream().await.unwrap();
        send.write_all(b"ping").await.unwrap();
        send.flush().await.unwrap();
        let (mut reply, mut read) = session.device_relay.accept_stream().await.unwrap();
        let mut bytes = [0; 4];
        read.read_exact(&mut bytes).await.unwrap();
        assert_eq!(&bytes, b"ping");
        reply.write_all(b"pong").await.unwrap();
        reply.flush().await.unwrap();
        recv.read_exact(&mut bytes).await.unwrap();
        assert_eq!(&bytes, b"pong");
    })
    .await
    .unwrap();

    expire_sessions(state, deadline).await.unwrap();
    expire_sessions(state, deadline).await.unwrap();
    assert!(state.sessions.lock().await.links.is_empty());
    assert!(state.sessions.lock().await.pending.is_empty());
    for id in [&session.id, &direct] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_some()
        );
        assert_eq!(end_reasons(state, id).await, ["control_disconnected"]);
    }
    session.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn registration_reconciles_only_active_sessions_for_the_authenticated_device() {
    let directory = tempfile::tempdir().unwrap();
    let server = crate::start(platform_config(&directory)).await.unwrap();
    let state = &server.state;
    let key = Arc::new(DeviceIdentity::generate().unwrap());
    let device = connect_control(&server, key.clone()).await;
    let foreign = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    for peer in [&device, &foreign] {
        peer.register(None, "Controlled", Platform::Linux, vec![])
            .await
            .unwrap();
    }
    let controller = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    let listed = confirmed_direct(&device, &controller).await;
    let missing = confirmed_direct(&device, &controller).await;
    let ended = confirmed_direct(&device, &controller).await;
    let foreign_id = confirmed_direct(&foreign, &controller).await;
    device
        .report_session(SessionReport {
            session_id: ended.clone(),
            path: "direct".into(),
            ended: true,
            ..Default::default()
        })
        .await
        .unwrap();
    let old_connection: i64 = session_row(state, &listed).await.get("device_connection");
    let foreign_connection: i64 = session_row(state, &foreign_id)
        .await
        .get("device_connection");
    drop_control(state, &foreign).await;

    let replacement = connect_control(&server, key).await;
    let reported = vec![
        listed.clone(),
        listed.clone(),
        foreign_id.clone(),
        ended.clone(),
        "unknown".into(),
    ];
    replacement.set_active_session_ids_source(move || reported.clone());
    let assigned = replacement
        .register(None, "Replacement", Platform::Linux, vec![])
        .await
        .unwrap();
    device.disconnect();
    let new_connection = state.online.lock().await[&assigned].connection as i64;
    assert_ne!(old_connection, new_connection);
    let row = session_row(state, &listed).await;
    assert_eq!(row.get::<i64, _>("device_connection"), new_connection);
    assert!(row.get::<Option<i64>, _>("ended_at").is_none());
    assert!(platform_end_causes(state, &listed).await.is_empty());
    let row = session_row(state, &missing).await;
    assert!(row.get::<Option<i64>, _>("ended_at").is_some());
    let row = session_row(state, &foreign_id).await;
    assert_eq!(row.get::<i64, _>("device_connection"), foreign_connection);
    assert!(row.get::<Option<i64>, _>("ended_at").is_none());
    let row = session_row(state, &ended).await;
    assert_eq!(row.get::<i64, _>("device_connection"), old_connection);
    assert!(row.get::<Option<i64>, _>("ended_at").is_some());
    {
        let sessions = state.sessions.lock().await;
        assert_eq!(sessions.pending.len(), 1);
        assert!(sessions.pending.contains_key(&foreign_id));
    }

    // A second registration and a late ended report cannot duplicate either event.
    replacement
        .register(None, "Replacement", Platform::Linux, vec![])
        .await
        .unwrap();
    replacement
        .report_session(SessionReport {
            session_id: missing.clone(),
            path: "direct".into(),
            ended: true,
            ..Default::default()
        })
        .await
        .unwrap();
    assert_eq!(end_reasons(state, &missing).await, ["control_disconnected"]);
    assert_eq!(platform_end_causes(state, &missing).await, ["peer"]);
    assert_eq!(platform_end_causes(state, &ended).await, ["peer"]);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn empty_registration_list_ends_pending_sessions_for_the_registered_device() {
    let directory = tempfile::tempdir().unwrap();
    let server = crate::start(platform_config(&directory)).await.unwrap();
    let state = &server.state;
    let key = Arc::new(DeviceIdentity::generate().unwrap());
    let device = connect_control(&server, key.clone()).await;
    let other = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    for peer in [&device, &other] {
        peer.register(None, "Controlled", Platform::Linux, vec![])
            .await
            .unwrap();
    }
    let controller = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    let pending = [
        confirmed_direct(&device, &controller).await,
        confirmed_direct(&device, &controller).await,
    ];
    let other_id = confirmed_direct(&other, &controller).await;
    drop_control(state, &device).await;
    drop_control(state, &other).await;
    assert_eq!(state.sessions.lock().await.pending.len(), 3);

    let replacement = connect_control(&server, key).await;
    replacement.set_active_session_ids_source(Vec::new);
    replacement
        .register(None, "Replacement", Platform::Linux, vec![])
        .await
        .unwrap();
    for id in &pending {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_some()
        );
    }
    {
        let sessions = state.sessions.lock().await;
        assert_eq!(sessions.pending.len(), 1);
        assert!(sessions.pending.contains_key(&other_id));
    }
    assert!(
        session_row(state, &other_id)
            .await
            .get::<Option<i64>, _>("ended_at")
            .is_none()
    );
    assert!(end_reasons(state, &other_id).await.is_empty());
    assert!(platform_end_causes(state, &other_id).await.is_empty());

    replacement
        .register(None, "Replacement", Platform::Linux, vec![])
        .await
        .unwrap();
    for id in &pending {
        assert_eq!(end_reasons(state, id).await, ["control_disconnected"]);
        assert_eq!(platform_end_causes(state, id).await, ["peer"]);
    }
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn restart_grace_restores_reported_sessions_and_expires_legacy_and_unconfirmed_rows() {
    let directory = tempfile::tempdir().unwrap();
    let config = platform_config(&directory);
    let server = crate::start(config.clone()).await.unwrap();
    let key = Arc::new(DeviceIdentity::generate().unwrap());
    let empty_key = Arc::new(DeviceIdentity::generate().unwrap());
    let legacy_key = Arc::new(DeviceIdentity::generate().unwrap());
    let device = connect_control(&server, key.clone()).await;
    let empty = connect_control(&server, empty_key.clone()).await;
    let legacy = connect_control(&server, legacy_key.clone()).await;
    for peer in [&device, &empty, &legacy] {
        peer.register(None, "Controlled", Platform::Linux, vec![])
            .await
            .unwrap();
    }
    let controller = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    let listed = confirmed_direct(&device, &controller).await;
    let omitted = confirmed_direct(&device, &controller).await;
    let empty_list = confirmed_direct(&empty, &controller).await;
    let no_list = confirmed_direct(&legacy, &controller).await;
    server.shutdown().await.unwrap();
    drop((device, empty, legacy, controller));

    // An interrupted process can leave an old, unconfirmed row on disk.
    let unconfirmed = "old-unconfirmed";
    let store = crate::db::Store::open(&config.data_dir).await.unwrap();
    sqlx::query(
        "INSERT INTO sessions (id, controller_device_id, device_id, device_key,
             controller_connection, device_connection, path, started_at, tenant_id)
         SELECT ?1, controller_device_id, device_id, device_key, controller_connection,
             device_connection, path, started_at - 120000, tenant_id FROM sessions WHERE id = ?2",
    )
    .bind(unconfirmed)
    .bind(&no_list)
    .execute(&store.pool)
    .await
    .unwrap();
    store.close().await;

    let before = Instant::now();
    let server = crate::start(config).await.unwrap();
    let state = &server.state;
    let deadline = {
        let sessions = state.sessions.lock().await;
        assert_eq!(sessions.pending.len(), 5);
        sessions.pending[&listed].deadline
    };
    assert!(deadline >= before + RECONCILIATION_GRACE);
    assert!(deadline <= Instant::now() + RECONCILIATION_GRACE);
    let previous: i64 = session_row(state, &listed).await.get("device_connection");
    let device = connect_control(&server, key).await;
    let reported = listed.clone();
    device.set_active_session_ids_source(move || vec![reported.clone()]);
    let assigned = device
        .register(
            Some("renamed-device".into()),
            "Controlled",
            Platform::Linux,
            vec![],
        )
        .await
        .unwrap();
    let next = state.online.lock().await[&assigned].connection as i64;
    assert!(next > previous);
    assert_eq!(
        session_row(state, &listed)
            .await
            .get::<i64, _>("device_connection"),
        next
    );

    let empty = connect_control(&server, empty_key).await;
    empty.set_active_session_ids_source(Vec::new);
    empty
        .register(None, "Controlled", Platform::Linux, vec![])
        .await
        .unwrap();
    for id in [&omitted, &empty_list] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_some()
        );
        assert_eq!(end_reasons(state, id).await, ["server_restarted"]);
        assert_eq!(platform_end_causes(state, id).await, ["server"]);
    }

    let legacy = connect_control(&server, legacy_key).await;
    legacy
        .register(None, "Legacy", Platform::Linux, vec![])
        .await
        .unwrap();
    // A bare Register provides no evidence that the legacy client has zero sessions.
    expire_sessions(state, deadline - Duration::from_millis(1))
        .await
        .unwrap();
    for id in [&listed, &no_list, unconfirmed] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_none()
        );
        assert!(platform_end_causes(state, id).await.is_empty());
    }
    expire_sessions(state, deadline).await.unwrap();
    assert!(state.sessions.lock().await.pending.is_empty());
    for id in [&no_list, unconfirmed] {
        assert!(
            session_row(state, id)
                .await
                .get::<Option<i64>, _>("ended_at")
                .is_some()
        );
        assert_eq!(end_reasons(state, id).await, ["server_restarted"]);
        assert_eq!(platform_end_causes(state, id).await, ["server"]);
    }
    assert!(
        session_row(state, &listed)
            .await
            .get::<Option<i64>, _>("ended_at")
            .is_none()
    );
    assert!(platform_end_causes(state, &listed).await.is_empty());
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn losing_relay_cleanup_preserves_the_reported_direct_session() {
    let session = RelaySession::new().await;
    assert_eq!(session.row().await.get::<String, _>("path"), "relay");
    session.report_direct(false, 42).await;
    session.close_losing_relay().await;
    let row = session.row().await;
    assert_eq!(row.get::<String, _>("path"), "direct");
    assert_eq!(row.get::<i64, _>("confirmed"), 1);
    assert!(row.get::<Option<i64>, _>("ended_at").is_none());
    assert_eq!(row.get::<i64, _>("bytes"), 42);
    assert!(session.end_reasons().await.is_empty());
    // Relay cleanup must leave both registration connections usable.
    for connection in [&session.device, &session.controller] {
        connection
            .register(None, "Still online", Platform::Linux, vec![])
            .await
            .unwrap();
    }
    session.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn a_closed_relay_ends_its_session_unless_the_device_reports_another_path() {
    for moved in [true, false] {
        let session = RelaySession::new().await;
        let state = &session.server.state;
        session.close_losing_relay().await;
        let deadline = state.sessions.lock().await.pending[&session.id].deadline;
        expire_sessions(state, deadline - Duration::from_millis(1))
            .await
            .unwrap();
        assert!(session.end_reasons().await.is_empty());
        if moved {
            session.report_direct(false, 0).await;
        }
        expire_sessions(state, deadline).await.unwrap();
        let ended = session.row().await.get::<Option<i64>, _>("ended_at");
        assert_eq!(ended.is_none(), moved);
        if moved {
            assert!(session.end_reasons().await.is_empty());
            session.report_direct(true, 42).await;
            assert_eq!(session.end_reasons().await, ["device_report"]);
        } else {
            assert_eq!(session.end_reasons().await, ["relay_ended"]);
        }
        session.server.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn a_platform_session_that_left_its_relay_is_billed_for_the_relayed_bytes() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    for relay_closes_first in [true, false] {
        let directory = tempfile::tempdir().unwrap();
        let config = platform_config(&directory);
        let session = RelaySession::start(directory, config).await;
        session
            .device
            .report_session(SessionReport {
                session_id: session.id.clone(),
                path: "relay".into(),
                ..Default::default()
            })
            .await
            .unwrap();
        let (mut send, _recv) = session.controller_relay.open_stream().await.unwrap();
        send.write_all(&[7; 1000]).await.unwrap();
        send.flush().await.unwrap();
        let (_reply, mut read) = session.device_relay.accept_stream().await.unwrap();
        read.read_exact(&mut [0; 1000]).await.unwrap();

        if relay_closes_first {
            session.close_losing_relay().await;
            session.report_direct(false, 1 << 40).await;
        } else {
            session.report_direct(false, 1 << 40).await;
            session.controller_relay.close("session migrated");
        }
        let state = &session.server.state;
        assert!(state.sessions.lock().await.pending.is_empty());
        let row = session.row().await;
        assert!(row.get::<Option<i64>, _>("ended_at").is_none());
        assert_eq!(row.get::<String, _>("path"), "relay");

        session.report_direct(true, 1 << 40).await;
        let event: String =
            sqlx::query_scalar("SELECT detail FROM platform_events WHERE type = 'session.end'")
                .fetch_one(&state.store.pool)
                .await
                .unwrap();
        let event: Value = serde_json::from_str(&event).unwrap();
        assert!(
            (1000..10_000).contains(&event["bytes"].as_u64().unwrap()),
            "{event}"
        );
        session.server.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn final_direct_report_ends_the_session_before_or_after_relay_cleanup() {
    for cleanup_first in [true, false] {
        let session = RelaySession::new().await;
        session.report_direct(false, 42).await;
        if cleanup_first {
            session.close_losing_relay().await;
        }
        session.report_direct(true, 1024).await;
        let row = session.row().await;
        assert_eq!(row.get::<String, _>("path"), "direct");
        assert!(row.get::<Option<i64>, _>("ended_at").is_some());
        assert_eq!(row.get::<i64, _>("bytes"), 1024);
        assert_eq!(session.end_reasons().await, ["device_report"]);
        assert!(session.server.state.sessions.lock().await.links.is_empty());
        session.server.shutdown().await.unwrap();
    }
}

async fn termination(events: &mut broadcast::Receiver<Event>, id: &str) {
    loop {
        if let Event::TerminateSession(event) = events.recv().await.unwrap() {
            assert_eq!(event.session_id, id);
            assert_eq!(event.reason, "administrator");
            return;
        }
    }
}

#[tokio::test]
async fn administrator_can_terminate_direct_sessions_before_or_after_relay_cleanup() {
    for cleanup_first in [true, false] {
        let session = RelaySession::new().await;
        session.report_direct(false, 42).await;
        if cleanup_first {
            session.close_losing_relay().await;
        }
        let mut device_events = session.device.events();
        let mut controller_events = session.controller.events();
        let (result, (), ()) = tokio::time::timeout(Duration::from_secs(6), async {
            tokio::join!(
                terminate_one(
                    &session.server.state,
                    crate::db::DEFAULT_TENANT,
                    &session.id
                ),
                termination(&mut device_events, &session.id),
                termination(&mut controller_events, &session.id),
            )
        })
        .await
        .unwrap();
        result.unwrap();
        let row = session.row().await;
        assert!(row.get::<Option<i64>, _>("ended_at").is_some());
        assert_eq!(row.get::<String, _>("path"), "direct");
        assert_eq!(row.get::<i64, _>("bytes"), 42);
        assert_eq!(session.end_reasons().await, ["administrator"]);
        tokio::time::timeout(Duration::from_secs(1), async {
            tokio::join!(
                session.device_relay.closed(),
                session.controller_relay.closed()
            );
        })
        .await
        .unwrap();
        assert!(session.server.state.sessions.lock().await.links.is_empty());
        session.server.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn only_the_controlled_public_key_can_report_bound_or_upgraded_sessions() {
    let session = RelaySession::new().await;
    let outsider = DeviceIdentity::generate().unwrap().public_identity();
    for selected_path in ["relay", "direct"] {
        if selected_path == "direct" {
            session.report_direct(false, 42).await;
        }
        for key in [session.controller_key, outsider] {
            for path in ["direct", "relay"] {
                for ended in [false, true] {
                    let error = report(
                        &session.server.state,
                        key,
                        SessionReport {
                            session_id: session.id.clone(),
                            path: path.into(),
                            ended,
                            bytes: 9000,
                            agent_action: None,
                        },
                    )
                    .await
                    .unwrap_err();
                    assert_eq!(error.status, StatusCode::FORBIDDEN);
                }
            }
        }
        let row = session.row().await;
        assert_eq!(row.get::<String, _>("path"), selected_path);
        assert!(row.get::<Option<i64>, _>("ended_at").is_none());
        assert_eq!(
            row.get::<i64, _>("bytes"),
            if selected_path == "direct" { 42 } else { 0 }
        );
        assert_eq!(session.end_reasons().await, Vec::<String>::new());
        assert_eq!(session.server.state.sessions.lock().await.links.len(), 1);
    }
    // The owning key still has permission to submit the final report.
    report(
        &session.server.state,
        session.device_key,
        SessionReport {
            session_id: session.id.clone(),
            path: "direct".into(),
            ended: true,
            bytes: 1024,
            agent_action: None,
        },
    )
    .await
    .unwrap();
    assert!(
        session
            .row()
            .await
            .get::<Option<i64>, _>("ended_at")
            .is_some()
    );
    session.server.shutdown().await.unwrap();
}
