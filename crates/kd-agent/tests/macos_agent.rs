#![cfg(target_os = "macos")]

use std::{
    io::{BufRead, BufReader, Write},
    net::TcpListener,
    os::unix::{fs::PermissionsExt, net::UnixStream},
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

use base64::{Engine, prelude::BASE64_STANDARD};
use kd_sdk::KubeDesk;
use serde_json::{Value, json};

struct Process(Child);
impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn request(socket: &Path, value: Value) -> Value {
    let mut stream = UnixStream::connect(socket).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(30)))
        .unwrap();
    writeln!(stream, "{value}").unwrap();
    let mut line = String::new();
    BufReader::new(stream).read_line(&mut line).unwrap();
    serde_json::from_str(&line).unwrap()
}

#[test]
fn screen_recording_probe_exits_without_starting_or_printing() {
    let directory = tempfile::tempdir().unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_kubedesk-agent"))
        .arg("--probe-screen-recording")
        .env("KD_DATA_DIR", directory.path())
        .env("RUST_LOG", "trace")
        .output()
        .unwrap();
    assert!(matches!(output.status.code(), Some(0 | 1)));
    assert!(output.stdout.is_empty());
    assert!(output.stderr.is_empty());
    assert!(directory.path().read_dir().unwrap().next().is_none());
}

#[test]
fn private_helper_acquires_and_releases_the_app_identity_and_verifier() {
    let directory = tempfile::tempdir().unwrap();
    let data = directory.path().join("core");
    let agent = directory.path().join("agent");
    let child = Command::new(env!("CARGO_BIN_EXE_kubedesk-agent"))
        .args(["--permissions", "--data-dir"])
        .arg(&agent)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let mut child = Process(child);
    let socket = agent.join("control.sock");
    let deadline = Instant::now() + Duration::from_secs(10);
    // Bind creates the socket before the helper sets its final permissions.
    while !std::fs::metadata(&socket)
        .is_ok_and(|metadata| metadata.permissions().mode() & 0o777 == 0o600)
    {
        assert!(
            child.0.try_wait().unwrap().is_none(),
            "helper exited before creating its socket"
        );
        assert!(Instant::now() < deadline, "private helper socket timed out");
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(
        std::fs::metadata(&socket).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let status = request(&socket, json!({"method":"status"}));
    assert_eq!(status["state"]["permissions"]["applicable"], true);
    assert_eq!(status["state"]["enabled"], false);
    assert_eq!(status["state"]["sharedHostState"], true);
    assert!(!data.exists());
    assert_eq!(request(&socket, json!({"method":"enable"}))["ok"], false);
    assert_eq!(
        request(
            &socket,
            json!({"method":"configure","server":"https://example.com","serverKey":"invalid"})
        )["ok"],
        false
    );
    assert!(!agent.join("agent.json").exists());
    let port = TcpListener::bind("127.0.0.1:0").unwrap();
    let server = format!("http://{}", port.local_addr().unwrap());
    let key = kd_sdk::run(async {
        let app = KubeDesk::builder().data_dir(data.clone()).server("").build().unwrap();
        app.set_password(Some("example host password".into())).unwrap();
        let key = app.public_key();
        assert_eq!(
            request(&socket, json!({"method":"configure","server":server,"serverKey":BASE64_STANDARD.encode(key)}))["ok"],
            true,
        );
        assert_eq!(request(&socket, json!({"method":"enable"}))["ok"], false);
        key
    }).unwrap();
    let restored = request(&socket, json!({"method":"enable"}));
    assert_eq!(restored["ok"], true);
    assert_eq!(restored["state"]["hasPassword"], true);
    assert!(agent.join("panel.sock").exists());
    assert!(!agent.join("core").exists());
    let settings = std::fs::read_to_string(data.join("settings.toml")).unwrap();
    assert!(!settings.contains("example host password"));
    assert!(settings.contains("fixed_password"));
    kd_sdk::run(async {
        assert!(
            KubeDesk::builder()
                .data_dir(data.clone())
                .server("")
                .build()
                .is_err()
        );
        assert_eq!(request(&socket, json!({"method":"disable"}))["ok"], true);
        let reopened = KubeDesk::builder()
            .data_dir(data.clone())
            .server("")
            .build()
            .unwrap();
        assert_eq!(reopened.public_key(), key);
    })
    .unwrap();
    assert_eq!(request(&socket, json!({"method":"unknown"}))["ok"], false);
    assert_eq!(
        request(&socket, json!({"method":"prepareUpdate"}))["ok"],
        true
    );
    assert_eq!(
        request(&socket, json!({"method":"shutdownForUpdate"}))["ok"],
        true
    );
    let deadline = Instant::now() + Duration::from_secs(5);
    while child.0.try_wait().unwrap().is_none() {
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(!socket.exists());
}
