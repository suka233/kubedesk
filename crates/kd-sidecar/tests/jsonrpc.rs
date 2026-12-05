use std::{
    collections::VecDeque,
    fs::File,
    io::{Read, Seek},
    process::Stdio,
    time::Duration,
};

use kd_sdk::{ConnectOptions, KubeDesk, Permission};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines},
    process::{Child, ChildStdin, ChildStdout, Command},
    task::LocalSet,
};

struct Rpc {
    child: Child,
    input: ChildStdin,
    output: Lines<BufReader<ChildStdout>>,
    stderr: File,
    pending: VecDeque<Value>,
    transcript: Vec<Value>,
    next: u64,
}
impl Rpc {
    fn spawn() -> Self {
        let stderr = tempfile::tempfile().unwrap();
        let mut child = Command::new(env!("CARGO_BIN_EXE_kubedesk-sidecar"))
            .arg("--pattern")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::from(stderr.try_clone().unwrap()))
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        Self {
            input: child.stdin.take().unwrap(),
            output: BufReader::new(child.stdout.take().unwrap()).lines(),
            child,
            stderr,
            pending: VecDeque::new(),
            transcript: Vec::new(),
            next: 1,
        }
    }
    async fn send(&mut self, method: &str, params: Value) -> u64 {
        let id = self.next;
        self.next += 1;
        self.raw(
            json!({"jsonrpc":"2.0", "id":id, "method":method, "params":params})
                .to_string()
                .as_bytes(),
        )
        .await;
        id
    }
    async fn raw(&mut self, bytes: &[u8]) {
        let result = async {
            self.input.write_all(bytes).await?;
            self.input.write_all(b"\n").await?;
            self.input.flush().await
        }
        .await;
        if let Err(error) = result {
            self.fail(&format!("could not write to stdin: {error}"))
                .await;
        }
    }
    async fn fail(&mut self, reason: &str) -> ! {
        let status = match tokio::time::timeout(Duration::from_secs(5), self.child.wait()).await {
            Ok(Ok(status)) => status.to_string(),
            Ok(Err(error)) => format!("could not get exit status: {error}"),
            Err(_) => "still running".into(),
        };
        self.stderr.rewind().unwrap();
        let mut stderr = Vec::new();
        self.stderr.read_to_end(&mut stderr).unwrap();
        panic!(
            "RPC {reason}\nProcess status: {status}\nStderr:\n{}",
            String::from_utf8_lossy(&stderr)
        );
    }
    async fn read(&mut self) -> Value {
        let line =
            match tokio::time::timeout(Duration::from_secs(30), self.output.next_line()).await {
                Ok(Ok(Some(line))) => line,
                Ok(Ok(None)) => self.fail("process ended before replying").await,
                Ok(Err(error)) => self.fail(&format!("could not read stdout: {error}")).await,
                Err(_) => self.fail("output deadline expired").await,
            };
        let value: Value = serde_json::from_str(&line).expect("stdout must contain only JSON");
        assert_eq!(value["jsonrpc"], "2.0");
        self.transcript.push(value.clone());
        value
    }
    async fn matching(&mut self, predicate: impl Fn(&Value) -> bool) -> Value {
        if let Some(index) = self.pending.iter().position(&predicate) {
            return self.pending.remove(index).unwrap();
        }
        loop {
            let value = self.read().await;
            if predicate(&value) {
                return value;
            }
            self.pending.push_back(value);
        }
    }
    async fn response(&mut self, id: u64) -> Value {
        self.matching(|value| value["id"] == id).await
    }
    async fn call(&mut self, method: &str, params: Value) -> Value {
        let id = self.send(method, params).await;
        let response = self.response(id).await;
        assert!(response.get("error").is_none(), "{method}: {response}");
        response["result"].clone()
    }
    async fn event(&mut self, method: &str) -> Value {
        self.matching(|value| value["method"] == method).await["params"].clone()
    }
    async fn error(&mut self, method: &str, params: Value, code: i64, name: Option<&str>) {
        let id = self.send(method, params).await;
        let response = self.response(id).await;
        assert_eq!(response["error"]["code"], code, "{response}");
        if let Some(name) = name {
            assert_eq!(response["error"]["data"]["code"], name, "{response}");
        }
    }
    async fn job_state(&mut self, task: &Value, state: &str) -> Value {
        loop {
            let update = self.event("session.files.jobs").await;
            if let Some(job) = update["jobs"]
                .as_array()
                .unwrap()
                .iter()
                .find(|job| job["task_id"] == task["task_id"] && job["state"] == state)
            {
                return job.clone();
            }
        }
    }
    async fn initialize(&mut self, server: &str, directory: &std::path::Path) -> Value {
        self.call("initialize", json!({"server":server, "data_dir":directory, "device_name":"Example device", "log":true})).await
    }
    async fn shutdown(&mut self) {
        self.call("shutdown", json!({})).await;
        // Keep stdin open: shutdown must not wait for another read or EOF.
        assert!(
            tokio::time::timeout(Duration::from_secs(10), self.child.wait())
                .await
                .unwrap()
                .unwrap()
                .success()
        );
    }
}

async fn server(directory: &std::path::Path) -> kd_server::RunningServer {
    kd_server::start(kd_server::Config {
        data_dir: directory.join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    })
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stdio_approval_sdk_chat_and_disconnect() {
    LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let server = server(directory.path()).await;
        let address = format!("http://{}", server.http_addr);
        let mut rpc = Rpc::spawn();
        let initialized = rpc.initialize(&address, &directory.path().join("host")).await;
        assert_eq!(initialized["server_first_use"], true);
        assert!(initialized["fingerprint"].as_str().unwrap().len() > 16);
        rpc.call("host.start", json!({"approval":"host", "permissions":["chat"]})).await;
        let viewer = KubeDesk::builder().server(&address).data_dir(directory.path().join("viewer")).build().unwrap();
        let peer_id = initialized["device_id"].as_str().unwrap().to_owned();
        let connecting = tokio::task::spawn_local(async move { viewer.connect(&peer_id, ConnectOptions { permissions:vec![Permission::Chat], ..Default::default() }).await });
        let approval = rpc.event("approval.request").await;
        assert_eq!(approval["permissions"], json!(["chat"]));
        assert_eq!(approval["sas"].as_str().unwrap().len(), 6);
        assert!(approval["expires_at"].as_u64().unwrap() > 0);
        rpc.error("approval.respond", json!({"request_id":approval["request_id"], "approve":true, "permissions":["input"]}), -32602, None).await;
        rpc.call("approval.respond", json!({"request_id":approval["request_id"], "approve":true, "permissions":["chat"]})).await;
        let started = rpc.event("session.started").await;
        assert_eq!(started["sas"], approval["sas"]);
        let mut session = tokio::time::timeout(Duration::from_secs(20), connecting).await.unwrap().unwrap().unwrap();
        assert_eq!(session.permissions(), vec![Permission::Chat]);
        assert_eq!(session.peer().sas, started["sas"].as_str().unwrap());
        session.send_chat("hello from SDK 测试").await.unwrap();
        let chat = rpc.event("session.chat").await;
        assert_eq!(chat["text"], "hello from SDK 测试");
        assert_eq!(chat["session_id"], started["session_id"]);
        rpc.call("session.chat.send", json!({"session_id":started["session_id"], "text":"hello from host ✓"})).await;
        assert_eq!(tokio::time::timeout(Duration::from_secs(10), session.recv_chat()).await.unwrap().unwrap(), "hello from host ✓");
        let listed = rpc.call("sessions.list", json!({})).await;
        assert_eq!(listed.as_array().unwrap().len(), 1);
        assert_eq!(listed[0]["session_id"], started["session_id"]);
        rpc.call("sessions.disconnect", json!({"session_id":started["session_id"]})).await;
        let ended = rpc.event("session.ended").await;
        assert_eq!(ended["reason"], "Closed(DisconnectedByHost)");
        session.close().await.unwrap();
        assert_eq!(rpc.call("sessions.list", json!({})).await, json!([]));
        rpc.call("host.stop", json!({})).await;
        rpc.shutdown().await;
        println!("stdio transcript:");
        for value in rpc.transcript { println!("{value}"); }
        server.shutdown().await.unwrap();
    }).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn controller_password_rotation_errors_and_host_stop() {
    let directory = tempfile::tempdir().unwrap();
    let server = server(directory.path()).await;
    let address = format!("http://{}", server.http_addr);
    let mut host = Rpc::spawn();
    let init = host
        .initialize(&address, &directory.path().join("host"))
        .await;
    let first = host
        .call(
            "host.start",
            json!({"approval":"auto", "one_time_password":true, "permissions":["chat"]}),
        )
        .await;
    let fresh = host.call("host.refresh_password", json!({})).await;
    assert_ne!(first["one_time_password"], fresh["one_time_password"]);
    let mut viewer = Rpc::spawn();
    viewer
        .initialize(&address, &directory.path().join("viewer"))
        .await;
    viewer.error("connect", json!({"peer_id":init["device_id"], "password":first["one_time_password"], "path":"relay"}), -32003, Some("wrong_password")).await;
    let connected = viewer.call("connect", json!({"peer_id":init["device_id"], "password":fresh["one_time_password"], "path":"relay"})).await;
    assert_eq!(
        host.event("host.password").await["one_time_password"],
        fresh["one_time_password"]
    );
    let rotated = host.event("host.password").await;
    assert_ne!(rotated["one_time_password"], fresh["one_time_password"]);
    let started = host.event("session.started").await;
    viewer
        .call(
            "session.chat.send",
            json!({"session_id":connected["session_id"], "text":"controller to host"}),
        )
        .await;
    assert_eq!(
        host.event("session.chat").await["text"],
        "controller to host"
    );
    host.call(
        "session.chat.send",
        json!({"session_id":started["session_id"], "text":"host to controller"}),
    )
    .await;
    assert_eq!(
        viewer.event("session.chat").await["text"],
        "host to controller"
    );
    viewer.error("session.input.send", json!({"session_id":connected["session_id"], "event":{"type":"text", "text":"forbidden"}}), -32004, Some("rejected")).await;
    viewer
        .call(
            "session.close",
            json!({"session_id":connected["session_id"]}),
        )
        .await;
    host.event("session.ended").await;
    viewer.event("session.ended").await;
    host.call(
        "host.set_password",
        json!({"password":"example fixed password"}),
    )
    .await;
    let fixed = viewer.call("connect", json!({"peer_id":init["device_id"], "password":"example fixed password", "path":"direct"})).await;
    host.event("session.started").await;
    viewer
        .call("session.close", json!({"session_id":fixed["session_id"]}))
        .await;
    viewer.event("session.ended").await;
    host.event("session.ended").await;
    let combined = viewer.call("connect", json!({"peer_id":init["device_id"], "password":rotated["one_time_password"], "path":"relay"})).await;
    host.event("session.started").await;
    assert_ne!(
        host.event("host.password").await["one_time_password"],
        rotated["one_time_password"]
    );
    host.call("host.stop", json!({})).await;
    let ended = viewer.event("session.ended").await;
    assert_eq!(ended["session_id"], combined["session_id"]);
    assert_eq!(ended["reason"], "Closed(HostShutdown)");
    host.call("host.set_password", json!({"password":null}))
        .await;
    host.error(
        "approval.respond",
        json!({"request_id":"expired", "approve":true}),
        -32002,
        Some("not_found"),
    )
    .await;
    viewer
        .error(
            "connect",
            json!({"peer_id":"missing-device", "path":"relay"}),
            -32002,
            Some("not_found"),
        )
        .await;
    host.shutdown().await;
    viewer.shutdown().await;
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn standard_errors_notifications_limits_eof_and_storage_reuse() {
    let directory = tempfile::tempdir().unwrap();
    let mut rpc = Rpc::spawn();
    rpc.raw(b"{").await;
    assert_eq!(rpc.read().await["error"]["code"], -32700);
    rpc.raw(b"[]").await;
    assert_eq!(rpc.read().await["error"]["code"], -32600);
    rpc.raw(br#"{"jsonrpc":"2.0","id":true,"method":"initialize"}"#)
        .await;
    assert_eq!(rpc.read().await["error"]["code"], -32600);
    rpc.error("missing.method", json!({}), -32601, None).await;
    rpc.error("session.missing", json!({}), -32601, None).await;
    for method in [
        "session.audio.set",
        "session.privacy.set",
        "session.power",
        "host.permissions.set",
        "session.view_only.set",
        "wake",
        "lan.discover",
        "host.discovery.set",
        "session.recording.set",
        "guest.create",
    ] {
        rpc.error(method, json!({}), -32000, None).await;
    }
    rpc.error("host.start", json!({"approval":"auto"}), -32000, None)
        .await;
    let initialized = rpc.initialize("", directory.path()).await;
    rpc.event("server.status").await;
    rpc.error("initialize", json!({"server":""}), -32000, None)
        .await;
    rpc.error("missing.method", json!({}), -32601, None).await;
    rpc.error("sessions.list", json!([]), -32602, None).await;
    rpc.error("host.start", json!({"approval":"invalid"}), -32602, None)
        .await;
    rpc.error(
        "host.start",
        json!({"approval":"auto", "permissions":["invalid_permission"]}),
        -32602,
        None,
    )
    .await;
    rpc.raw(br#"{"jsonrpc":"2.0","method":"missing.method"}"#)
        .await;
    rpc.raw(&vec![b'x'; 1024 * 1024 + 2]).await;
    let response = rpc.read().await;
    assert_eq!(
        response["error"]["code"], -32700,
        "notifications must not emit replies"
    );
    rpc.call(
        "host.start",
        json!({"approval":"deny", "permissions":["chat"]}),
    )
    .await;
    rpc.shutdown().await;
    let mut reopened = Rpc::spawn();
    let second = reopened.initialize("", directory.path()).await;
    assert_eq!(initialized["device_id"], second["device_id"]);
    assert_eq!(initialized["fingerprint"], second["fingerprint"]);
    // EOF should cleanly stop the initialized process without a shutdown request.
    drop(reopened.input);
    assert!(
        tokio::time::timeout(Duration::from_secs(10), reopened.child.wait())
            .await
            .unwrap()
            .unwrap()
            .success()
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn persisted_server_pin_and_explicit_refusal() {
    let directory = tempfile::tempdir().unwrap();
    let server = server(directory.path()).await;
    let address = format!("http://{}", server.http_addr);
    let host_dir = directory.path().join("host");
    let mut host = Rpc::spawn();
    let initial = host.initialize(&address, &host_dir).await;
    assert_eq!(initial["server_first_use"], true);
    host.shutdown().await;
    let mut host = Rpc::spawn();
    let remembered = host.initialize(&address, &host_dir).await;
    assert_eq!(remembered["server_first_use"], false);
    assert_eq!(remembered["device_id"], initial["device_id"]);
    host.call(
        "host.start",
        json!({"approval":"host", "permissions":["chat"]}),
    )
    .await;
    let mut viewer = Rpc::spawn();
    viewer
        .initialize(&address, &directory.path().join("viewer"))
        .await;
    let attempt = viewer
        .send(
            "connect",
            json!({"peer_id":initial["device_id"], "path":"relay"}),
        )
        .await;
    let approval = host.event("approval.request").await;
    host.call(
        "approval.respond",
        json!({"request_id":approval["request_id"], "approve":false}),
    )
    .await;
    let refusal = viewer.response(attempt).await;
    assert_eq!(refusal["error"]["data"]["code"], "rejected");
    assert_eq!(host.call("sessions.list", json!({})).await, json!([]));
    host.shutdown().await;
    viewer.shutdown().await;
    let wrong_key = KubeDesk::builder()
        .server("")
        .data_dir(directory.path().join("different-identity"))
        .build()
        .unwrap()
        .public_key();
    let settings_path = host_dir.join("settings.toml");
    let mut settings: toml::Value =
        toml::from_str(&std::fs::read_to_string(&settings_path).unwrap()).unwrap();
    settings["server_pins"][&address] = toml::Value::Array(
        wrong_key
            .into_iter()
            .map(|byte| toml::Value::Integer(byte.into()))
            .collect(),
    );
    std::fs::write(settings_path, toml::to_string(&settings).unwrap()).unwrap();
    let mut mismatched = Rpc::spawn();
    mismatched
        .error(
            "initialize",
            json!({"server":address, "data_dir":host_dir}),
            -32007,
            Some("server_key_mismatch"),
        )
        .await;
    mismatched.shutdown().await;
    server.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn sdk_video_and_rpc_input_use_session_drivers() {
    LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let server = server(directory.path()).await;
        let address = format!("http://{}", server.http_addr);
        let mut host = Rpc::spawn();
        let init = host.initialize(&address, &directory.path().join("host")).await;
        host.call("host.start", json!({"approval":"auto", "permissions":["view","input","chat"]})).await;
        let viewer = KubeDesk::builder().server(&address).data_dir(directory.path().join("native-viewer")).build().unwrap();
        let mut session = match viewer.connect(init["device_id"].as_str().unwrap(), ConnectOptions::default()).await {
            Ok(session) => session,
            Err(error) => host.fail(&format!("SDK viewer could not connect: {error}")).await,
        };
        let frame = tokio::time::timeout(Duration::from_secs(10), session.next_frame()).await.unwrap().unwrap();
        assert_eq!((frame.width, frame.height), (320, 180));
        session.close().await.unwrap();
        host.event("session.ended").await;
        let mut controller = Rpc::spawn();
        controller.initialize(&address, &directory.path().join("rpc-viewer")).await;
        let connection = controller.call("connect", json!({"peer_id":init["device_id"], "permissions":["chat","input"], "path":"direct"})).await;
        for event in [json!({"type":"key", "code":"KeyA", "down":true}), json!({"type":"key", "code":"KeyA", "down":false}), json!({"type":"text", "text":"Input test ✓"}), json!({"type":"wheel", "dx":0, "dy":1, "unit":"line"})] {
            controller.call("session.input.send", json!({"session_id":connection["session_id"], "event":event})).await;
        }
        controller.error("session.input.send", json!({"session_id":connection["session_id"], "event":{"type":"key", "code":"UnknownKey", "down":true}}), -32602, None).await;
        controller.call("session.close", json!({"session_id":connection["session_id"]})).await;
        controller.shutdown().await;
        host.shutdown().await;
        server.shutdown().await.unwrap();
    }).await;
}

#[cfg(unix)]
#[tokio::test]
async fn unix_socket_is_private_and_removed_after_shutdown() {
    use std::{io::ErrorKind, os::unix::fs::PermissionsExt};
    let directory = tempfile::tempdir_in(std::env::temp_dir()).unwrap();
    std::fs::set_permissions(directory.path(), std::fs::Permissions::from_mode(0o700)).unwrap();
    let path = directory.path().join("rpc.sock");
    let mut child = Command::new(env!("CARGO_BIN_EXE_kubedesk-sidecar"))
        .arg("--socket")
        .arg(&path)
        .arg("--pattern")
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let stream = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            assert!(
                child.try_wait().unwrap().is_none(),
                "socket process exited before accepting a connection"
            );
            match tokio::net::UnixStream::connect(&path).await {
                Ok(stream) => break stream,
                Err(error)
                    if matches!(
                        error.kind(),
                        ErrorKind::NotFound | ErrorKind::ConnectionRefused
                    ) =>
                {
                    tokio::time::sleep(Duration::from_millis(10)).await
                }
                Err(error) => panic!("{error}"),
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(
        std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let (read, mut write) = stream.into_split();
    let mut lines = BufReader::new(read).lines();
    write
        .write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"shutdown\"}\n")
        .await
        .unwrap();
    let response: Value = serde_json::from_str(&lines.next_line().await.unwrap().unwrap()).unwrap();
    assert_eq!(response["result"], json!({}));
    assert!(
        tokio::time::timeout(Duration::from_secs(10), child.wait())
            .await
            .unwrap()
            .unwrap()
            .success()
    );
    assert!(!path.exists());
    assert!(child.wait_with_output().await.unwrap().stdout.is_empty());
}

#[cfg(unix)]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn c_host_static_library_build_and_run_script() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let c_target = root.join("target/c-host-test");
    let result = tokio::time::timeout(
        Duration::from_secs(600),
        Command::new("sh")
            .current_dir(&root)
            .env("CARGO_TARGET_DIR", &c_target)
            .arg("examples/c-host/build.sh")
            .output(),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(
        result.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&result.stdout),
        String::from_utf8_lossy(&result.stderr)
    );
    let directory = tempfile::tempdir().unwrap();
    let server = server(directory.path()).await;
    let configuration = json!({"server":format!("http://{}", server.http_addr), "data_dir":directory.path().join("host"), "device_name":"C example"}).to_string();
    let result = tokio::time::timeout(
        Duration::from_secs(45),
        Command::new("sh")
            .current_dir(&root)
            .env("CARGO_TARGET_DIR", &c_target)
            .arg("examples/c-host/run.sh")
            .arg(configuration)
            .args(["0.25", "--pattern"])
            .env("KD_C_HOST_SKIP_BUILD", "1")
            .output(),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(
        result.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&result.stdout),
        String::from_utf8_lossy(&result.stderr)
    );
    let events: Vec<Value> = String::from_utf8(result.stdout)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert!(
        events
            .iter()
            .any(|event| event["id"] == 1 && event["result"]["device_id"].is_string())
    );
    assert!(events.iter().any(|event| {
        event["id"] == 2
            && event["result"]["one_time_password"]
                .as_str()
                .is_some_and(|password| password.len() == 12)
    }));
    assert!(
        events
            .iter()
            .any(|event| event["id"] == 3 && event["result"] == json!({}))
    );
    for event in events {
        println!("C host: {event}");
    }
    server.shutdown().await.unwrap();
}

async fn api(router: &axum::Router, method: &str, path: &str, token: &str, body: Value) -> Value {
    use axum::{
        body::{Body, to_bytes},
        extract::ConnectInfo,
        http::Request,
    };
    use tower::ServiceExt;
    let mut request = Request::builder()
        .method(method)
        .uri(format!("/api/v1{path}"))
        .header("Content-Type", "application/json");
    if !token.is_empty() {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    let mut request = request
        .body(if body.is_null() {
            Body::empty()
        } else {
            Body::from(body.to_string())
        })
        .unwrap();
    request.extensions_mut().insert(ConnectInfo(
        "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
    ));
    let response = router.clone().oneshot(request).await.unwrap();
    assert_eq!(response.status(), 200);
    serde_json::from_slice(
        &to_bytes(response.into_body(), 2 * 1024 * 1024)
            .await
            .unwrap(),
    )
    .unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn rpc_files_clipboard_terminal_and_forward_contract() {
    use tokio::io::AsyncReadExt;
    let directory = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: directory.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    kd_server::create_admin(&config, "admin".into(), "admin-test-password".into())
        .await
        .unwrap();
    let server = kd_server::start(config).await.unwrap();
    let router = server.router();
    let login = api(
        &router,
        "POST",
        "/auth/login",
        "",
        json!({"username":"admin","password":"admin-test-password"}),
    )
    .await;
    let token = login["access_token"].as_str().unwrap();
    let mut policy = api(&router, "GET", "/policies/global", token, Value::Null).await;
    policy["permissions"]["terminal"] = json!(true);
    policy["permissions"]["tunnel"] = json!(true);
    api(&router, "PUT", "/policies/global", token, policy).await;
    let host_root = directory.path().join("host-files");
    let local_root = directory.path().join("local-files");
    std::fs::create_dir_all(&host_root).unwrap();
    std::fs::create_dir_all(&local_root).unwrap();
    let bytes = vec![173u8; 700_000];
    std::fs::write(local_root.join("example.bin"), &bytes).unwrap();
    let address = format!("http://{}", server.http_addr);
    let mut host = Rpc::spawn();
    let init = host
        .initialize(&address, &directory.path().join("host"))
        .await;
    host.call("host.start",json!({"approval":"auto","permissions":["chat","file_read","file_write","terminal","tunnel"],"file_root":host_root})).await;
    let mut viewer = Rpc::spawn();
    viewer
        .initialize(&address, &directory.path().join("viewer"))
        .await;
    let connected=viewer.call("connect",json!({"peer_id":init["device_id"],"permissions":["chat","file_read","file_write","terminal","tunnel"],"path":"relay"})).await;
    let id = &connected["session_id"];
    host.event("session.started").await;
    // Disabling an unopened clipboard never touches the platform clipboard.
    viewer
        .call(
            "session.clipboard.set_enabled",
            json!({"session_id":id,"enabled":false}),
        )
        .await;
    viewer
        .error(
            "session.clipboard.set_enabled",
            json!({"session_id":id,"enabled":true}),
            -32004,
            Some("rejected"),
        )
        .await;
    viewer
        .call(
            "session.files.open",
            json!({"session_id":id,"local_root":local_root}),
        )
        .await;
    viewer
        .call(
            "session.files.mkdir",
            json!({"session_id":id,"path":"uploads"}),
        )
        .await;
    let upload=viewer.call("session.files.upload",json!({"session_id":id,"paths":["example.bin"],"target":"uploads","policy":"overwrite"})).await;
    loop {
        let jobs = viewer.event("session.files.jobs").await;
        if jobs["jobs"]
            .as_array()
            .unwrap()
            .iter()
            .any(|job| job["task_id"] == upload["task_id"] && job["state"] == "done")
        {
            break;
        }
    }
    assert_eq!(
        std::fs::read(host_root.join("uploads/example.bin")).unwrap(),
        bytes
    );
    let conflict = viewer
        .call(
            "session.files.upload",
            json!({"session_id":id,"paths":["example.bin"],"target":"uploads","policy":"ask"}),
        )
        .await;
    viewer.job_state(&conflict, "conflict").await;
    viewer
        .call(
            "session.files.pause",
            json!({"session_id":id,"task_id":conflict["task_id"]}),
        )
        .await;
    viewer.job_state(&conflict, "paused").await;
    viewer
        .call(
            "session.files.resume",
            json!({"session_id":id,"task_id":conflict["task_id"]}),
        )
        .await;
    assert!(viewer.job_state(&conflict, "conflict").await["conflict"].is_object());
    viewer.call("session.files.resolve_conflict",json!({"session_id":id,"task_id":conflict["task_id"],"policy":"skip","apply_to_all":true})).await;
    viewer.job_state(&conflict, "done").await;
    let cancelled = viewer
        .call(
            "session.files.upload",
            json!({"session_id":id,"paths":["example.bin"],"target":"uploads","policy":"ask"}),
        )
        .await;
    viewer.job_state(&cancelled, "conflict").await;
    viewer
        .call(
            "session.files.cancel",
            json!({"session_id":id,"task_id":cancelled["task_id"]}),
        )
        .await;
    viewer.job_state(&cancelled, "cancelled").await;
    let jobs = viewer
        .call("session.files.jobs", json!({"session_id":id}))
        .await;
    assert!(
        jobs.as_array()
            .unwrap()
            .iter()
            .any(|job| job["task_id"] == cancelled["task_id"] && job["state"] == "cancelled")
    );
    let local = viewer
        .call("session.files.list_local", json!({"session_id":id}))
        .await;
    assert!(
        local
            .as_array()
            .unwrap()
            .iter()
            .any(|entry| entry["name"] == "example.bin")
    );
    let entries = viewer
        .call(
            "session.files.list",
            json!({"session_id":id,"path":"uploads"}),
        )
        .await;
    assert_eq!(entries[0]["name"], "example.bin");
    viewer
        .call(
            "session.files.rename",
            json!({"session_id":id,"from":"uploads/example.bin","to":"uploads/renamed.bin"}),
        )
        .await;
    let download = viewer
        .call(
            "session.files.download",
            json!({"session_id":id,"paths":["uploads/renamed.bin"],"policy":"overwrite"}),
        )
        .await;
    loop {
        let jobs = viewer.event("session.files.jobs").await;
        if jobs["jobs"]
            .as_array()
            .unwrap()
            .iter()
            .any(|job| job["task_id"] == download["task_id"] && job["state"] == "done")
        {
            break;
        }
    }
    assert_eq!(
        std::fs::read(local_root.join("renamed.bin")).unwrap(),
        bytes
    );
    viewer
        .call(
            "session.files.remove",
            json!({"session_id":id,"path":"uploads","recursive":true}),
        )
        .await;
    #[cfg(unix)]
    {
        let terminal = viewer
            .call(
                "session.terminal.open",
                json!({"session_id":id,"shell":"/bin/sh","rows":24,"columns":80}),
            )
            .await;
        viewer.call("session.terminal.resize",json!({"session_id":id,"terminal_id":terminal["terminal_id"],"rows":37,"columns":111})).await;
        viewer.call("session.terminal.write",json!({"session_id":id,"terminal_id":terminal["terminal_id"],"data":b"stty size\necho rpc-terminal\nexit\n".to_vec()})).await;
        let mut output = Vec::new();
        loop {
            let event = viewer
                .matching(|value| {
                    matches!(
                        value["method"].as_str(),
                        Some("session.terminal.data" | "session.terminal.ended")
                    )
                })
                .await;
            if event["method"] == "session.terminal.ended" {
                assert_eq!(event["params"]["exit_code"], 0);
                break;
            }
            output.extend(
                event["params"]["data"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|byte| byte.as_u64().unwrap() as u8),
            );
        }
        let output = String::from_utf8_lossy(&output);
        assert!(output.contains("37 111"), "{output}");
        assert!(output.contains("rpc-terminal"));
        let terminal = viewer
            .call(
                "session.terminal.open",
                json!({"session_id":id,"shell":"/bin/sh","rows":24,"columns":80}),
            )
            .await;
        viewer
            .call(
                "session.terminal.close",
                json!({"session_id":id,"terminal_id":terminal["terminal_id"]}),
            )
            .await;
        assert_eq!(
            viewer.event("session.terminal.ended").await["terminal_id"],
            terminal["terminal_id"]
        );
    }
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let echo = tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let mut bytes = Vec::new();
        stream.read_to_end(&mut bytes).await.unwrap();
        stream.write_all(&bytes).await.unwrap();
        stream.shutdown().await.unwrap();
    });
    let forward = viewer
        .call(
            "session.forward.open",
            json!({"session_id":id,"local_port":0,"remote_host":"127.0.0.1","remote_port":port}),
        )
        .await;
    let mut stream = tokio::net::TcpStream::connect(forward["local_addr"].as_str().unwrap())
        .await
        .unwrap();
    stream.write_all(b"forward contract bytes").await.unwrap();
    stream.shutdown().await.unwrap();
    let mut reply = Vec::new();
    tokio::time::timeout(Duration::from_secs(10), stream.read_to_end(&mut reply))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(reply, b"forward contract bytes");
    echo.await.unwrap();
    viewer
        .call(
            "session.forward.close",
            json!({"session_id":id,"forward_id":forward["forward_id"]}),
        )
        .await;
    assert_eq!(
        viewer.event("session.forward.started").await["forward_id"],
        forward["forward_id"]
    );
    assert_eq!(
        viewer.event("session.forward.ended").await["forward_id"],
        forward["forward_id"]
    );
    let revoked = viewer
        .call(
            "session.forward.open",
            json!({"session_id":id,"local_port":0,"remote_host":"127.0.0.1","remote_port":port}),
        )
        .await;
    let mut policy = api(&router, "GET", "/policies/global", token, Value::Null).await;
    policy["permissions"]["tunnel"] = json!(false);
    api(&router, "PUT", "/policies/global", token, policy).await;
    let ended = viewer.event("session.forward.ended").await;
    assert_eq!(ended["forward_id"], revoked["forward_id"]);
    assert_eq!(ended["reason"], "permission_revoked");
    let permissions = viewer.event("session.permissions").await;
    assert!(
        !permissions["permissions"]
            .as_array()
            .unwrap()
            .iter()
            .any(|permission| permission == "tunnel")
    );
    viewer
        .call(
            "session.chat.send",
            json!({"session_id":id,"text":"features kept chat alive"}),
        )
        .await;
    assert_eq!(
        host.event("session.chat").await["text"],
        "features kept chat alive"
    );
    viewer.call("session.close", json!({"session_id":id})).await;
    host.shutdown().await;
    viewer.shutdown().await;
    server.shutdown().await.unwrap();
}

#[cfg(all(
    not(feature = "files"),
    not(feature = "terminal"),
    not(feature = "tunnel")
))]
#[tokio::test]
async fn compiled_out_rpc_features_report_unsupported() {
    let directory = tempfile::tempdir().unwrap();
    let mut rpc = Rpc::spawn();
    rpc.initialize("", directory.path()).await;
    for method in [
        "session.files.open",
        "session.files.jobs",
        "session.terminal.open",
        "session.forward.open",
    ] {
        rpc.error(
            method,
            json!({"session_id":"missing"}),
            -32010,
            Some("unsupported"),
        )
        .await;
    }
    rpc.error(
        "host.start",
        json!({"approval":"auto","permissions":["file_read"]}),
        -32010,
        Some("unsupported"),
    )
    .await;
    rpc.call(
        "host.start",
        json!({"approval":"auto","permissions":["chat"]}),
    )
    .await;
    rpc.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn assistance_rpc_uses_current_grants_and_local_view_only_without_opening_os_devices() {
    let root = tempfile::tempdir().unwrap();
    let server = server(root.path()).await;
    let address = format!("http://{}", server.http_addr);
    let mut host = Rpc::spawn();
    let initialized = host.initialize(&address, &root.path().join("host")).await;
    host.call(
        "host.start",
        json!({"approval":"auto","permissions":["chat","input"]}),
    )
    .await;
    let mut viewer = Rpc::spawn();
    viewer
        .initialize(&address, &root.path().join("viewer"))
        .await;
    let connected = viewer
        .call(
            "connect",
            json!({"peer_id":initialized["device_id"],"permissions":["chat","input"],"view_only":true}),
        )
        .await;
    let started = host.event("session.started").await;
    let outgoing = connected["session_id"].clone();
    let incoming = started["session_id"].clone();
    viewer
        .error(
            "session.input.send",
            json!({"session_id":outgoing,"event":{"type":"text","text":"initially blocked"}}),
            -32004,
            Some("rejected"),
        )
        .await;
    viewer
        .call(
            "session.view_only.set",
            json!({"session_id":outgoing,"enabled":false}),
        )
        .await;
    viewer
        .call(
            "session.input.send",
            json!({"session_id":outgoing,"event":{"type":"text","text":"allowed"}}),
        )
        .await;
    host.error(
        "host.permissions.set",
        json!({"session_id":incoming,"permissions":["chat","input","view"]}),
        -32004,
        Some("rejected"),
    )
    .await;
    viewer
        .call(
            "session.view_only.set",
            json!({"session_id":outgoing,"enabled":true}),
        )
        .await;
    viewer
        .error(
            "session.input.send",
            json!({"session_id":outgoing,"event":{"type":"text","text":"blocked"}}),
            -32004,
            Some("rejected"),
        )
        .await;
    viewer
        .call(
            "session.audio.set",
            json!({"session_id":outgoing,"enabled":false}),
        )
        .await;
    viewer
        .error(
            "session.audio.set",
            json!({"session_id":outgoing,"enabled":true}),
            -32004,
            Some("rejected"),
        )
        .await;
    viewer
        .error(
            "session.power",
            json!({"session_id":outgoing,"action":"lock"}),
            -32004,
            Some("rejected"),
        )
        .await;
    viewer
        .error(
            "session.privacy.set",
            json!({"session_id":outgoing,"enabled":true}),
            -32004,
            Some("rejected"),
        )
        .await;
    host.call(
        "host.permissions.set",
        json!({"session_id":incoming,"permissions":["input"]}),
    )
    .await;
    viewer.event("session.permissions").await;
    viewer
        .error(
            "session.chat.send",
            json!({"session_id":outgoing,"text":"revoked"}),
            -32004,
            Some("rejected"),
        )
        .await;
    host.call(
        "host.permissions.set",
        json!({"session_id":incoming,"permissions":["chat","input"]}),
    )
    .await;
    viewer.event("session.permissions").await;
    viewer
        .call(
            "session.chat.send",
            json!({"session_id":outgoing,"text":"granted again"}),
        )
        .await;
    assert_eq!(host.event("session.chat").await["text"], "granted again");
    host.call("host.discovery.set", json!({"enabled":false}))
        .await;
    viewer
        .call("session.close", json!({"session_id":outgoing}))
        .await;
    host.call("host.stop", json!({})).await;
    viewer.shutdown().await;
    host.shutdown().await;
    server.shutdown().await.unwrap();
}

#[cfg(any(
    not(feature = "audio"),
    not(feature = "assist"),
    not(feature = "recording")
))]
#[tokio::test]
async fn compiled_out_assistance_reports_unsupported_without_creating_resources() {
    let directory = tempfile::tempdir().unwrap();
    let mut rpc = Rpc::spawn();
    for method in [
        "session.audio.set",
        "session.power",
        "session.recording.set",
        "guest.create",
    ] {
        rpc.error(method, json!({}), -32000, None).await;
    }
    rpc.initialize("", directory.path()).await;
    for (method, enabled) in [
        ("session.audio.set", cfg!(feature = "audio")),
        ("session.power", cfg!(feature = "assist")),
        ("session.privacy.set", cfg!(feature = "assist")),
        ("host.discovery.set", cfg!(feature = "assist")),
        ("lan.discover", cfg!(feature = "assist")),
        ("wake", cfg!(feature = "assist")),
        ("guest.create", cfg!(feature = "assist")),
        ("session.recording.set", cfg!(feature = "recording")),
    ] {
        if !enabled {
            rpc.error(
                method,
                json!({"session_id":"missing"}),
                -32010,
                Some("unsupported"),
            )
            .await;
        }
    }
    #[cfg(not(feature = "recording"))]
    {
        let path = directory.path().join("disabled.kdvr");
        rpc.error(
            "connect",
            json!({"peer_id":"example-device", "recording":path}),
            -32010,
            Some("unsupported"),
        )
        .await;
        assert!(!path.exists());
        assert!(!directory.path().join("disabled.kdvr.idx").exists());
    }
    for (permission, enabled) in [
        ("audio", cfg!(feature = "audio")),
        ("restart", cfg!(feature = "assist")),
        ("privacy", cfg!(feature = "assist")),
    ] {
        if !enabled {
            rpc.error(
                "host.start",
                json!({"approval":"auto", "permissions":[permission]}),
                -32010,
                Some("unsupported"),
            )
            .await;
        }
    }
    rpc.call(
        "host.start",
        json!({"approval":"auto", "permissions":["chat"]}),
    )
    .await;
    rpc.shutdown().await;
}
