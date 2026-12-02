use super::*;
use crate::{Config, RunningServer};
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_proto::v1::{PeerRole, Platform};
use kd_rendezvous::{ControlConnection, Event, ServerPin, Transports, discover_with_pin};
use kd_transport::Link;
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
        let server = crate::start(Config {
            data_dir: directory.path().into(),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Config::default()
        })
        .await
        .unwrap();
        let info = discover_with_pin(
            &format!("http://{}", server.http_addr),
            &mut ServerPin::Manual(server.public_key()),
        )
        .await
        .unwrap()
        .0;
        let device_key = Arc::new(DeviceIdentity::generate().unwrap());
        let controller_key = Arc::new(DeviceIdentity::generate().unwrap());
        let device = ControlConnection::connect(
            info.clone(),
            device_key.clone(),
            Transports::websocket_only(),
        )
        .await
        .unwrap();
        let controller =
            ControlConnection::connect(info, controller_key.clone(), Transports::websocket_only())
                .await
                .unwrap();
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
        let mut ended = self.server.state.session_links.lock().await[&self.id]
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
                .session_links
                .lock()
                .await
                .contains_key(&self.id)
        );
    }

    async fn row(&self) -> SqliteRow {
        sqlx::query("SELECT path, confirmed, ended_at, bytes FROM sessions WHERE id = ?")
            .bind(&self.id)
            .fetch_one(&self.server.state.store.pool)
            .await
            .unwrap()
    }

    async fn end_reasons(&self) -> Vec<String> {
        let details: Vec<String> = sqlx::query_scalar(
            "SELECT detail FROM audit_events WHERE type = 'session_end' ORDER BY at",
        )
        .fetch_all(&self.server.state.store.pool)
        .await
        .unwrap();
        details
            .into_iter()
            .map(|detail| {
                let detail: Value = serde_json::from_str(&detail).unwrap();
                assert_eq!(detail["session_id"], self.id);
                detail["reason"].as_str().unwrap().to_owned()
            })
            .collect()
    }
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
        assert!(session.server.state.session_links.lock().await.is_empty());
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
        assert!(session.server.state.session_links.lock().await.is_empty());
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
        assert_eq!(session.server.state.session_links.lock().await.len(), 1);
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
