use std::{
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_sdk::unstable_internal::{
    internal::kd_input::{self, HidUsage, InputInjector, MouseButton, ScrollUnit},
    pattern_resources,
};
use kd_sdk::{Approval, HostEvent, HostOptions, KubeDesk};

#[derive(Debug, PartialEq)]
enum Input {
    Move(u64, f64, f64),
    Button(MouseButton, bool),
    Wheel(f64, f64, ScrollUnit),
    Key(u32, bool),
    Text(String),
    ReleaseAll,
}

struct Recorder(Arc<Mutex<Vec<Input>>>);

impl InputInjector for Recorder {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::Move(display, x, y));
        Ok(())
    }

    fn mouse_button(&mut self, button: MouseButton, down: bool) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::Button(button, down));
        Ok(())
    }

    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::Wheel(dx, dy, unit));
        Ok(())
    }

    fn key(&mut self, usage: HidUsage, down: bool) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::Key(usage.0, down));
        Ok(())
    }

    fn key_char(&mut self, _: char, _: bool) -> kd_input::Result<()> {
        panic!("text must reach the committed-text interface")
    }

    fn text(&mut self, text: &str) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::Text(text.into()));
        Ok(())
    }

    fn release_all(&mut self) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Input::ReleaseAll);
        Ok(())
    }
}

async fn closed_normally(host: &mut kd_sdk::HostHandle) {
    let reason = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let HostEvent::SessionEnded { reason, .. } = host.next_event().await.unwrap() {
                break reason;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(reason, "Closed(Normal)");
}

#[test]
fn script_reaches_pattern_host_saves_png_and_cleans_up_on_output_failure() {
    kd_sdk::run(async {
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
        let device = KubeDesk::builder()
            .server(&address)
            .server_key(server.public_key().to_bytes())
            .listen("127.0.0.1:0".parse().unwrap())
            .data_dir(directory.path().join("host"))
            .build()
            .unwrap();
        let inputs = Arc::new(Mutex::new(Vec::new()));
        let recorded = inputs.clone();
        let mut host = device
            .host_with_resources(
                HostOptions {
                    id: Some("probe-device".into()),
                    password: Some("example password".into()),
                    approval: Approval::Auto,
                    ..Default::default()
                },
                Rc::new(move || {
                    let mut resources = pattern_resources()?;
                    resources.input = Box::new(Recorder(recorded.clone()));
                    Ok(resources)
                }),
            )
            .await
            .unwrap();
        let script = directory.path().join("script.json");
        std::fs::write(
            &script,
            r#"[
            {"snapshot":"before"},
            {"move":[10,20]},
            {"click":"left"},
            {"click":"right"},
            {"double_click":"left"},
            {"wheel":[1.5,-2]},
            {"key":"KeyA","down":true},
            {"down":false,"key":"KeyA"},
            {"combo":["ControlLeft","KeyA"]},
            {"key":"ShiftLeft","down":true},
            {"combo":["ShiftLeft","KeyA"]},
            {"text":"Hello 你好 \uD83D\uDE00"},
            {"wait_ms":750},
            {"snapshot":"after"}
        ]"#,
        )
        .unwrap();
        let output_dir = directory.path().join("output");
        let result = tokio::time::timeout(
            Duration::from_secs(30),
            tokio::process::Command::new(env!("CARGO_BIN_EXE_remote-probe"))
                .args([
                    "--server",
                    &address,
                    "--id",
                    "probe-device",
                    "--password",
                    "example password",
                ])
                .arg("--data-dir")
                .arg(directory.path().join("viewer"))
                .arg("--script")
                .arg(&script)
                .arg("--out")
                .arg(&output_dir)
                .kill_on_drop(true)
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
        closed_normally(&mut host).await;
        let summary: serde_json::Value = serde_json::from_slice(&result.stdout).unwrap();
        assert_eq!(summary["success"], true);
        assert_eq!(summary["path"], "direct");
        assert!(summary["received_frames"].as_u64().unwrap() >= 5);
        assert!(summary["average_fps"].as_f64().unwrap() > 0.0);
        assert!(summary["rtt_ms"].as_f64().unwrap() > 0.0);
        assert!(summary["codec"].is_null());
        assert_eq!(summary["codec_status"], "unavailable-in-sdk");
        let diagnostics = String::from_utf8(result.stderr).unwrap();
        assert_eq!(
            diagnostics
                .lines()
                .filter(|line| line.starts_with("step="))
                .count(),
            14
        );
        assert!(diagnostics.contains("release_all=ok encrypted_close=ok"));
        assert!(!diagnostics.contains("example password"));
        let before = image::open(output_dir.join("before.png"))
            .unwrap()
            .to_rgb8();
        let after = image::open(output_dir.join("after.png")).unwrap().to_rgb8();
        assert_eq!(before.dimensions(), (320, 180));
        assert_eq!(after.dimensions(), (320, 180));
        assert_ne!(
            before.as_raw(),
            after.as_raw(),
            "wait must keep consuming new frames"
        );
        assert!(
            after.pixels().any(|pixel| pixel.0[0] > 100),
            "decoded moving block is missing"
        );
        // Check the events that actually crossed the encrypted session and
        // reached the host, including HID mapping, order and final key release.
        {
            let recorded = inputs.lock().unwrap();
            let events: Vec<_> = recorded
                .iter()
                .filter(|event| **event != Input::ReleaseAll)
                .collect();
            let expected = vec![
                Input::Move(1, 10.0, 20.0),
                Input::Button(MouseButton::Left, true),
                Input::Button(MouseButton::Left, false),
                Input::Button(MouseButton::Right, true),
                Input::Button(MouseButton::Right, false),
                Input::Button(MouseButton::Left, true),
                Input::Button(MouseButton::Left, false),
                Input::Button(MouseButton::Left, true),
                Input::Button(MouseButton::Left, false),
                Input::Wheel(1.5, 2.0, ScrollUnit::Line),
                Input::Key(0x070004, true),
                Input::Key(0x070004, false),
                Input::Key(0x0700e0, true),
                Input::Key(0x070004, true),
                Input::Key(0x070004, false),
                Input::Key(0x0700e0, false),
                Input::Key(0x0700e1, true),
                Input::Key(0x070004, true),
                Input::Key(0x070004, false),
                Input::Text("Hello 你好 😀".into()),
                Input::Key(0x0700e1, false),
            ];
            assert_eq!(events, expected.iter().collect::<Vec<_>>());
            assert_eq!(recorded.last(), Some(&Input::ReleaseAll));
        }
        println!("probe: {summary}; PNG dimensions=320x180; all input events verified");

        inputs.lock().unwrap().clear();
        std::fs::write(
            &script,
            r#"[{"key":"KeyB","down":true},{"snapshot":"blocked"}]"#,
        )
        .unwrap();
        let failure_dir = directory.path().join("failure");
        std::fs::create_dir_all(failure_dir.join("blocked.png")).unwrap();
        let failed = tokio::time::timeout(
            Duration::from_secs(30),
            tokio::process::Command::new(env!("CARGO_BIN_EXE_remote-probe"))
                .args([
                    "--server",
                    &address,
                    "--id",
                    "probe-device",
                    "--password",
                    "example password",
                ])
                .arg("--data-dir")
                .arg(directory.path().join("viewer"))
                .arg("--script")
                .arg(&script)
                .arg("--out")
                .arg(&failure_dir)
                .kill_on_drop(true)
                .output(),
        )
        .await
        .unwrap()
        .unwrap();
        assert!(!failed.status.success());
        let summary: serde_json::Value = serde_json::from_slice(&failed.stdout).unwrap();
        assert_eq!(summary["success"], false);
        closed_normally(&mut host).await;
        {
            let recorded = inputs.lock().unwrap();
            assert!(
                recorded.starts_with(&[Input::Key(0x070005, true), Input::Key(0x070005, false)])
            );
            assert_eq!(recorded.last(), Some(&Input::ReleaseAll));
        }
        println!("output failure: key release and authenticated Close verified");
        host.stop().await.unwrap();
        drop(host);
        drop(device);
        server.shutdown().await.unwrap();
    })
    .unwrap();
}
