use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, BufReader},
    process::Command,
};

#[tokio::test]
async fn join_accepts_https_short_links_and_contacts_the_link_origin_over_tls() {
    let directory = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let link = format!(
        "https://{}/g/Case_Sensitive-1",
        listener.local_addr().unwrap()
    );
    let mut child = Command::new(env!("CARGO_BIN_EXE_kubedesk"))
        .arg("--data-dir")
        .arg(directory.path())
        .args(["join", &link])
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut record = [0; 3];
        socket.read_exact(&mut record).await.unwrap();
        assert_eq!(
            &record[..2],
            &[0x16, 0x03],
            "expected a TLS handshake record"
        );
    })
    .await
    .unwrap();
    child.kill().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn headless_json_echo_and_sdk_only_example() {
    let directory = tempfile::tempdir().unwrap();
    let server = kd_server::start(kd_server::Config {
        data_dir: directory.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let address = format!("http://{}", server.http_addr);
    let binary = env!("CARGO_BIN_EXE_kubedesk");
    let mut host = Command::new(binary)
        .arg("--data-dir")
        .arg(directory.path().join("host"))
        .args([
            "serve",
            "--server",
            &address,
            "--id",
            "device-cli",
            "--password",
            "example password",
            "--approve",
            "auto",
            "--pattern",
            "--pattern-size",
            "320x180",
        ])
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut output = BufReader::new(host.stdout.take().unwrap()).lines();
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if output
                .next_line()
                .await
                .unwrap()
                .expect("host startup output")
                .starts_with("Hosting ID=")
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    let output = tokio::spawn(async move { while let Ok(Some(_)) = output.next_line().await {} });
    let result = tokio::time::timeout(
        Duration::from_secs(25),
        Command::new(binary)
            .arg("--data-dir")
            .arg(directory.path().join("viewer"))
            .args([
                "connect",
                "device-cli",
                "--server",
                &address,
                "--password",
                "example password",
                "--duration",
                "10",
                "--json",
            ])
            .kill_on_drop(true)
            .output(),
    )
    .await
    .expect("headless CLI did not finish within its deadline")
    .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let text = String::from_utf8(result.stdout).unwrap();
    let rows: Vec<serde_json::Value> = text
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    let summary = rows.last().unwrap();
    assert_eq!(summary["type"], "summary");
    assert_eq!(summary["path"], "direct");
    assert_eq!(summary["direct_route"], "lan");
    assert!(summary["bytes_sent"].as_u64().unwrap() > 0);
    assert!(summary["bytes_received"].as_u64().unwrap() > 0);
    assert!(
        summary["received_frames"].as_u64().unwrap() >= 30,
        "{rows:?}"
    );
    let mut last_sample_frames = 0;
    let mut advancing_samples = 0;
    for sample in &rows[..rows.len() - 1] {
        assert_eq!(sample["type"], "sample");
        let frames = sample["received_frames"].as_u64().unwrap();
        assert!(frames >= last_sample_frames);
        advancing_samples += usize::from(frames > last_sample_frames);
        last_sample_frames = frames;
    }
    assert!(advancing_samples >= 2, "{rows:?}");
    println!("CLI JSON: {summary}");

    let measure = |profile: &str, extra: &[&str]| {
        let mut command = Command::new(binary);
        command
            .arg("--data-dir")
            .arg(directory.path().join(profile))
            .args([
                "measure",
                "device-cli",
                "--server",
                &address,
                "--password",
                "example password",
                "--path",
                "direct",
                "--resolution",
                "320x180",
                "--fps",
                "30",
                "--bitrate-kbps",
                "1800",
                "--duration",
                "2",
                "--warmup",
                "1",
            ])
            .args(extra)
            .kill_on_drop(true);
        async move {
            let measured = tokio::time::timeout(Duration::from_secs(30), command.output())
                .await
                .unwrap()
                .unwrap();
            assert!(
                measured.status.success(),
                "{}",
                String::from_utf8_lossy(&measured.stderr)
            );
            serde_json::from_slice::<serde_json::Value>(&measured.stdout).unwrap()
        }
    };
    let report = measure("measure", &[]).await;
    assert_eq!(report["path"], "direct");
    assert_eq!(report["width"], 320);
    assert_eq!(report["height"], 180);
    assert_eq!(report["requested_fps"], 30);
    assert_eq!(report["requested_bitrate_bps"], 1_800_000);
    assert_eq!(report["gpu_decode_requested"], false);
    assert_eq!(report["decode_path"], "cpu");
    assert_eq!(report["decode_fallback_reasons"], serde_json::json!([]));
    assert!(report["decoded_frames"].as_u64().unwrap() > 0, "{report}");
    assert!(
        report["latency_ms"]["estimated_network"]["samples"]
            .as_u64()
            .unwrap()
            > 0,
        "{report}"
    );
    assert!(
        report["latency_ms"]["receive_to_decode"]["p99"].is_number(),
        "{report}"
    );
    assert!(
        report["latency_ms"]["decode_to_present"].is_null(),
        "{report}"
    );
    assert_eq!(
        report["latency_ms"].get("capture_dxgi_acquire_wait"),
        Some(&serde_json::Value::Null)
    );
    assert!(
        report["latency_ms"]
            .get("encode_codec_processing")
            .is_some()
    );
    println!("CLI video timing: {report}");

    let fallback = measure("measure-gpu", &["--gpu-decode", "--codec", "vp8"]).await;
    assert_eq!(fallback["gpu_decode_requested"], true);
    assert_eq!(fallback["codecs"], serde_json::json!(["CODEC_VP8"]));
    assert_eq!(fallback["decode_path"], "cpu");
    assert!(
        !fallback["decode_fallback_reasons"]
            .as_array()
            .unwrap()
            .is_empty(),
        "{fallback}"
    );
    assert_eq!(
        fallback["latency_ms"]["receive_to_decode_by_path"]["cpu"]["samples"],
        fallback["decoded_frames"]
    );
    assert!(fallback["presented_frames"].is_null());

    let result = tokio::time::timeout(
        Duration::from_secs(25),
        Command::new(binary)
            .arg("--data-dir")
            .arg(directory.path().join("echo"))
            .args([
                "echo",
                "--server",
                &address,
                "device-cli",
                "--password",
                "example password",
                "--path",
                "relay",
            ])
            .output(),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let echo = String::from_utf8(result.stdout).unwrap();
    assert!(echo.contains("verified=100"));
    assert!(echo.contains("path=relay-quic"));
    println!("CLI {}", echo.trim());

    // The example manifest has exactly one dependency. Execute the real binary
    // through Cargo so a clean workspace test also validates its standalone use.
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    // Keep standalone SDK features from replacing workspace library artifacts.
    let example_target = std::env::var_os("CARGO_TARGET_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| root.join("target"))
        .join("sdk-example");
    let result = tokio::time::timeout(
        Duration::from_secs(600),
        Command::new("cargo")
            .current_dir(&root)
            .args([
                "run",
                "--quiet",
                "-p",
                "sdk-echo",
                "--",
                &address,
                "device-cli",
                "example password",
            ])
            .env("CARGO_TARGET_DIR", example_target)
            .env("KD_DATA_DIR", directory.path().join("sdk-example"))
            .output(),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let example = String::from_utf8(result.stdout).unwrap();
    assert!(example.contains("echo verified;"));
    println!("SDK example: {}", example.trim());

    host.kill().await.unwrap();
    output.await.unwrap();
    let info = Command::new(binary)
        .arg("--data-dir")
        .arg(directory.path().join("host"))
        .arg("info")
        .output()
        .await
        .unwrap();
    assert!(
        info.status.success(),
        "{}",
        String::from_utf8_lossy(&info.stderr)
    );
    assert!(String::from_utf8_lossy(&info.stdout).contains("Device ID: device-cli"));
    server.shutdown().await.unwrap();
}

#[test]
fn build_config_is_embedded_and_info_is_offline() {
    let binary = env!("CARGO_BIN_EXE_kubedesk");
    let output = std::process::Command::new(binary)
        .arg("--print-build-config")
        .output()
        .unwrap();
    assert!(output.status.success());
    let config: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(config["product_name"], kd_sdk::build_config().product_name);
    assert_eq!(
        config["application_id"],
        kd_sdk::build_config().application_id
    );
    if option_env!("KD_BRAND_FILE").is_none() {
        assert_eq!(config["product_name"], "KubeDesk Dev");
        assert_eq!(config["application_id"], "com.usekube.kubedesk.dev");
    }
    assert_eq!(
        config["default_server"],
        kd_sdk::build_config().default_server
    );
    assert_eq!(
        config["server_public_key"],
        kd_sdk::build_config().server_public_key
    );
    assert_eq!(
        config["update_channel_url"],
        kd_sdk::build_config().update_channel_url
    );
    let directory = tempfile::tempdir().unwrap();
    let info = || {
        std::process::Command::new(binary)
            .arg("--data-dir")
            .arg(directory.path())
            .args(["info", "--server", "http://127.0.0.1:1"])
            .output()
            .unwrap()
    };
    let first = info();
    let second = info();
    assert!(first.status.success());
    assert_eq!(first.stdout, second.stdout);
    assert!(String::from_utf8_lossy(&first.stdout).contains("unregistered"));
    assert!(
        PathBuf::from(directory.path())
            .join("identity.key")
            .exists()
    );
}
