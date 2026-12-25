use super::*;
use serde_json::{Value, json};

const PASSWORD: &str = "example administrator password";

async fn request(commands: &mpsc::Sender<Command>, args: Value) -> Result<Value, BridgeError> {
    let (reply, result) = oneshot::channel();
    let request = crate::account::request(&args.to_string())?;
    assert!(
        commands
            .send(Command::Account(request, reply))
            .await
            .is_ok()
    );
    result
        .await
        .unwrap()
        .map(|text| serde_json::from_str(&text).unwrap())
}

async fn until_event(mut predicate: impl FnMut(&NativeEvent) -> bool) {
    tokio::time::timeout(Duration::from_secs(12), async {
        while !TEST_EVENTS.with(|events| events.borrow().iter().any(&mut predicate)) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("expected bridge event");
}

async fn start_bridge(
    path: &std::path::Path,
    address: &str,
    key: [u8; 32],
) -> (mpsc::Sender<Command>, tokio::task::JoinHandle<()>) {
    let mut root = Root::default();
    root.start(
        path.to_string_lossy().into_owned(),
        address.into(),
        Some(key.to_vec()),
        ApprovalMode::AlwaysConfirm,
        6,
        vec!["view".into()],
        false,
        false,
        None,
    )
    .await
    .unwrap();
    let (commands, receiver) = mpsc::channel(8);
    (
        commands,
        tokio::task::spawn_local(root.run(receiver, || Ok(Vec::new()))),
    )
}

async fn stop_bridge(commands: mpsc::Sender<Command>, task: tokio::task::JoinHandle<()>) {
    let (reply, result) = oneshot::channel();
    assert!(commands.send(Command::Stop(reply)).await.is_ok());
    result.await.unwrap().unwrap();
    drop(commands);
    task.await.unwrap();
}

#[test]
fn pending_claim_runs_once_after_the_host_reconnects_and_saved_account_restores() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let data = directory.path().join("core");
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), PASSWORD.into())
            .await
            .unwrap();
        let server = kd_server::start(config.clone()).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let pin = *server.public_key().as_bytes();
        let config = kd_server::Config {
            http_listen: server.http_addr,
            ..config
        };
        let online = |event: &NativeEvent| {
            event
                .client
                .as_ref()
                .is_some_and(|info| info.status == "online")
        };

        let (commands, task) = start_bridge(&data, &address, pin).await;
        until_event(online).await;
        request(&commands, json!({"kind":"configure","server":address}))
            .await
            .unwrap();
        let user = request(
            &commands,
            json!({"kind":"sign_in","username":"admin","password":PASSWORD}),
        )
        .await
        .unwrap();
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        server.shutdown().await.unwrap();
        until_event(|event| {
            event
                .client
                .as_ref()
                .is_some_and(|info| info.status == "connecting")
        })
        .await;
        let result = request(
            &commands,
            json!({"kind":"claim_this_device","user_id":user["id"]}),
        )
        .await
        .unwrap();
        assert_eq!(result, "pending");
        let saved_pending = || {
            let stored: Value =
                serde_json::from_slice(&std::fs::read(data.join("account.json")).unwrap()).unwrap();
            stored["pending_claim"].clone()
        };
        assert_eq!(saved_pending(), user["id"]);
        stop_bridge(commands, task).await;

        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        let (commands, task) = start_bridge(&data, &address, pin).await;
        let error = request(&commands, json!({"kind":"configure","server":address}))
            .await
            .unwrap_err();
        assert_eq!(error.code, "network");
        let server = kd_server::start(config).await.unwrap();
        until_event(online).await;
        assert_eq!(saved_pending(), user["id"]);
        let restored = request(&commands, json!({"kind":"restore"})).await.unwrap();
        assert_eq!(restored["id"], user["id"]);
        until_event(|event| event.kind == "account_device_claim").await;
        let results = TEST_EVENTS.with(|events| {
            events
                .borrow()
                .iter()
                .filter(|event| event.kind == "account_device_claim")
                .map(|event| serde_json::from_str::<Value>(&event.text).unwrap())
                .collect::<Vec<_>>()
        });
        assert_eq!(results, [json!({"user_id":user["id"], "result":"added"})]);
        assert!(saved_pending().is_null());
        let devices = request(&commands, json!({"kind":"devices"})).await.unwrap();
        let id = devices[0]["id"].clone();
        assert_eq!(devices[0]["is_local"], true);
        assert_eq!(devices[0]["owner"]["id"], user["id"]);
        assert_eq!(
            request(
                &commands,
                json!({"kind":"claim_this_device","user_id":user["id"]})
            )
            .await
            .unwrap(),
            "already_owned"
        );
        request(&commands, json!({"kind":"device_release","device_id":id}))
            .await
            .unwrap();
        let devices = request(&commands, json!({"kind":"devices"})).await.unwrap();
        assert_eq!(devices[0]["id"], id);
        assert_eq!(devices[0]["is_local"], true);
        assert!(devices[0]["owner"].is_null());
        stop_bridge(commands, task).await;
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn a_saved_claim_waits_until_other_account_requests_finish() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), PASSWORD.into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let mut root = Root::default();
        root.start(
            directory.path().join("core").to_string_lossy().into_owned(),
            address.clone(),
            Some(server.public_key().as_bytes().to_vec()),
            ApprovalMode::AlwaysConfirm,
            6,
            vec!["view".into()],
            false,
            false,
            None,
        )
        .await
        .unwrap();
        root.await_startup().await;
        root.server_status
            .as_mut()
            .unwrap()
            .wait_for(|status| matches!(status, HostServerStatus::Online))
            .await
            .unwrap();

        let desk = root.desk.clone().unwrap();
        let account =
            kd_sdk::account::AccountClient::for_desk(&address, desk.data_dir(), &desk).unwrap();
        let user = account.sign_in("admin", PASSWORD, None).await.unwrap();
        account
            .claim_device(&user.id, None, false, || async { unreachable!() })
            .await
            .unwrap();
        root.account = Some((address, account.clone()));
        TEST_EVENTS.with(|events| events.borrow_mut().clear());

        // Polled once, the request holds the account until its response is read.
        let mut devices = Box::pin(account.devices());
        assert!(
            tokio::time::timeout(Duration::ZERO, &mut devices)
                .await
                .is_err()
        );
        root.retry_device_claim();
        devices.await.unwrap();

        root.retry_device_claim();
        until_event(|event| {
            event.kind == "account_device_claim" && event.text.contains(r#""result":"added""#)
        })
        .await;
        server.shutdown().await.unwrap();
    })
    .unwrap();
}
