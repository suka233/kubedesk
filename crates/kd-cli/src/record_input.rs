use std::{cell::RefCell, fs::OpenOptions, io::Write, path::Path, rc::Rc};

use anyhow::{Context, Result};
use kd_sdk::unstable_internal::{
    ResourceFactory,
    internal::kd_input::{
        self, HidUsage, InputError, InputInjector, MomentumPhase, MouseButton, ScrollPhase,
        ScrollUnit,
    },
    pattern_resources,
};
use serde_json::{Value, json};

/// Records synthetic-display input without creating a native injector.
pub(crate) fn resources(path: &Path) -> Result<ResourceFactory> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = Rc::new(RefCell::new(
        options.open(path).context("create input recording")?,
    ));
    Ok(Rc::new(move || {
        let mut resources = pattern_resources()?;
        resources.input = Box::new(Recorder(file.clone()));
        let file = file.clone();
        resources.rebuild_input = Box::new(move |_| Ok(Box::new(Recorder(file.clone()))));
        Ok(resources)
    }))
}

struct Recorder(Rc<RefCell<std::fs::File>>);

impl Recorder {
    fn record(&self, event: Value) -> kd_input::Result<()> {
        let mut line = event.to_string();
        line.push('\n');
        self.0
            .borrow_mut()
            .write_all(line.as_bytes())
            .map_err(|source| InputError::Os {
                operation: "record input",
                source,
            })
    }
}

impl InputInjector for Recorder {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> kd_input::Result<()> {
        self.record(json!({"event": "mouse_move", "display": display, "x": x, "y": y}))
    }
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> kd_input::Result<()> {
        self.record(json!({"event": "mouse_button", "button": format!("{button:?}"), "down": down}))
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> kd_input::Result<()> {
        self.record(
            json!({"event": "mouse_wheel", "dx": dx, "dy": dy, "unit": format!("{unit:?}")}),
        )
    }
    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        phase: Option<ScrollPhase>,
        momentum: Option<MomentumPhase>,
    ) -> kd_input::Result<()> {
        self.record(json!({
            "event": "mouse_wheel", "dx": dx, "dy": dy, "unit": "Pixel",
            "phase": phase.map(|value| format!("{value:?}")),
            "momentum": momentum.map(|value| format!("{value:?}")),
        }))
    }
    fn key(&mut self, hid: HidUsage, down: bool) -> kd_input::Result<()> {
        self.record(json!({"event": "key", "hid": hid.0, "down": down}))
    }
    fn key_char(&mut self, ch: char, down: bool) -> kd_input::Result<()> {
        self.record(json!({"event": "key_char", "char": ch, "down": down}))
    }
    fn text(&mut self, text: &str) -> kd_input::Result<()> {
        self.record(json!({"event": "text", "text": text}))
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        self.record(json!({"event": "release_all"}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recording_is_exclusive_and_preserves_input_order_across_rebuild() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("input.jsonl");
        let factory = resources(&path).unwrap();
        assert!(resources(&path).is_err());
        let mut host = factory().unwrap();
        host.input.mouse_move(1, 12.0, 34.0).unwrap();
        host.input.mouse_button(MouseButton::Left, true).unwrap();
        host.input.mouse_button(MouseButton::Left, false).unwrap();
        host.input = (host.rebuild_input)(Vec::new()).unwrap();
        host.input.text("hello 世界\n").unwrap();
        host.input.release_all().unwrap();
        let events: Vec<Value> = std::fs::read_to_string(path)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        assert_eq!(events.len(), 5);
        assert_eq!(events[0]["x"], 12.0);
        assert_eq!(events[1]["down"], true);
        assert_eq!(events[2]["down"], false);
        assert_eq!(events[3]["text"], "hello 世界\n");
        assert_eq!(events[4]["event"], "release_all");
    }

    #[tokio::test]
    async fn pattern_host_records_scroll_gesture_and_momentum_over_loopback() {
        use kd_sdk::{Approval, ConnectOptions, HostOptions, InputEvent, KubeDesk, Permission};
        use std::time::Duration;

        tokio::task::LocalSet::new()
            .run_until(async {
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
                let desk = |name| {
                    KubeDesk::builder()
                        .server(&address)
                        .server_key(*server.public_key().as_bytes())
                        .listen("127.0.0.1:0".parse().unwrap())
                        .data_dir(directory.path().join(name))
                        .build()
                        .unwrap()
                };
                let recording = directory.path().join("input.jsonl");
                let mut host = desk("host")
                    .host_with_resources(
                        HostOptions {
                            id: Some("pattern-scroll".into()),
                            password: Some("example-password".into()),
                            approval: Approval::Auto,
                            pattern: true,
                            ..Default::default()
                        },
                        resources(&recording).unwrap(),
                    )
                    .await
                    .unwrap();
                let mut viewer = desk("viewer")
                    .connect(
                        "pattern-scroll",
                        ConnectOptions {
                            password: Some("example-password".into()),
                            permissions: vec![Permission::View, Permission::Input],
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap();
                let scroll = [
                    (0.0, 0.0, Some(kd_sdk::ScrollPhase::Began), None),
                    (0.5, 3.25, Some(kd_sdk::ScrollPhase::Changed), None),
                    (0.5, 1.75, Some(kd_sdk::ScrollPhase::Changed), None),
                    (0.0, 0.0, Some(kd_sdk::ScrollPhase::Ended), None),
                    (0.0, 1.25, None, Some(kd_sdk::MomentumPhase::Began)),
                    (0.0, 0.75, None, Some(kd_sdk::MomentumPhase::Continued)),
                    (0.0, 0.25, None, Some(kd_sdk::MomentumPhase::Continued)),
                    (0.0, 0.0, None, Some(kd_sdk::MomentumPhase::Ended)),
                ];
                for (dx, dy, phase, momentum) in scroll {
                    viewer
                        .send_input(InputEvent::Scroll {
                            dx,
                            dy,
                            phase,
                            momentum,
                        })
                        .await
                        .unwrap();
                    tokio::time::sleep(Duration::from_millis(16)).await;
                }
                let events = tokio::time::timeout(Duration::from_secs(5), async {
                    loop {
                        let events = std::fs::read_to_string(&recording)
                            .unwrap()
                            .lines()
                            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
                            .filter(|event| event["event"] == "mouse_wheel")
                            .collect::<Vec<_>>();
                        if events.len() >= scroll.len() {
                            break events;
                        }
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                })
                .await
                .unwrap();
                assert_eq!(events.len(), scroll.len());
                for (event, (dx, dy, phase, momentum)) in events.iter().zip(scroll) {
                    assert_eq!(
                        (event["dx"].as_f64(), event["dy"].as_f64()),
                        (Some(dx), Some(-dy))
                    );
                    assert_eq!(
                        event["phase"],
                        json!(phase.map(|phase| format!("{phase:?}")))
                    );
                    assert_eq!(
                        event["momentum"],
                        json!(momentum.map(|phase| format!("{phase:?}")))
                    );
                    println!("{event}");
                }
                viewer.close().await.unwrap();
                host.stop().await.unwrap();
                server.shutdown().await.unwrap();
            })
            .await;
    }
}
