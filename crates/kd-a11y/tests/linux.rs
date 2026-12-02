#![cfg(target_os = "linux")]

use anyhow::Context;
use kd_a11y::*;
use std::{
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant},
};

struct Fixture(Child);
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn fixture() -> anyhow::Result<(Fixture, WindowInfo)> {
    let child = Command::new("python3")
        .args(["-c", include_str!("fixtures/gtk_app.py")])
        .env("NO_AT_BRIDGE", "0")
        .env("GTK_MODULES", "gail:atk-bridge")
        .env("GSETTINGS_BACKEND", "memory")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .spawn()?;
    let mut fixture = Fixture(child);
    let started = Instant::now();
    while started.elapsed() < Duration::from_secs(10) {
        if let Some(status) = fixture.0.try_wait()? {
            anyhow::bail!("GTK fixture exited: {status}");
        }
        if let Some(window) = list_windows()?
            .into_iter()
            .find(|w| w.pid == fixture.0.id() && w.title == "Accessibility Fixture")
        {
            return Ok((fixture, window));
        }
        thread::sleep(Duration::from_millis(50));
    }
    anyhow::bail!("GTK fixture did not create a managed window")
}

fn query(name: &str, role: &str) -> Query {
    Query {
        name: Some(NameMatch::Exact(name.into())),
        role: Some(role.into()),
        automation_id: None,
    }
}

fn node<'a>(snapshot: &'a Snapshot, name: &str, role: &str) -> anyhow::Result<&'a Node> {
    let query = query(name, role);
    snapshot
        .root
        .walk()
        .find(|node| query.matches(node))
        .ok_or_else(|| anyhow::anyhow!("missing {role} {name:?}"))
}

fn snapshot(client: &Accessibility, window: &WindowInfo) -> anyhow::Result<Snapshot> {
    Ok(client.snapshot(WindowTarget::Window(window.id), SnapshotOptions::default())?)
}

#[test]
#[ignore = "requires Xvfb, an EWMH window manager, D-Bus, and the GTK accessibility bridge"]
fn windows_and_atspi_control_actions() -> anyhow::Result<()> {
    let (_fixture, window) = fixture()?;
    assert!(window.bounds.rect.width >= 480);
    assert!(window.bounds.rect.height >= 420);
    assert!(!window.process_name.is_empty());
    assert_eq!(window.is_minimized, Some(false));
    let status = Command::new("xdotool")
        .args(["windowactivate", "--sync", &window.id.0.to_string()])
        .status()?;
    assert!(status.success());
    assert!(
        list_windows()?
            .into_iter()
            .any(|w| w.id == window.id && w.is_foreground)
    );
    let pointer_before = Command::new("xdotool")
        .args(["getmouselocation", "--shell"])
        .output()?
        .stdout;
    let client = Accessibility::new()?;
    let started = Instant::now();
    let initial = loop {
        match snapshot(&client, &window) {
            Ok(tree) if node(&tree, "Apply", "button").is_ok() => break tree,
            result if started.elapsed() >= Duration::from_secs(10) => {
                anyhow::bail!("AT-SPI fixture not exported: {result:?}")
            }
            _ => thread::sleep(Duration::from_millis(100)),
        }
    };
    assert!(!initial.truncated);
    let apply = node(&initial, "Apply", "button")?;
    assert!(apply.bounds.is_some());
    client
        .perform(apply.id, Action::Invoke)
        .context("invoke fixture button")?;
    let tree = snapshot(&client, &window)?;
    assert!(tree.root.walk().any(|node| node.name == "Applied"));
    assert!(matches!(
        client.perform(apply.id, Action::Invoke),
        Err(Error::StaleElement)
    ));

    let entry = node(&tree, "Message", "text_field")?;
    client
        .perform(entry.id, Action::SetValue("Updated".into()))
        .context("set fixture entry value")?;
    client
        .perform(entry.id, Action::Focus)
        .context("focus fixture entry")?;
    let tree = snapshot(&client, &window)?;
    assert_eq!(
        node(&tree, "Message", "text_field")?.value.as_deref(),
        Some("Updated")
    );
    assert_eq!(
        node(&tree, "Message", "text_field")?.state.focused,
        Some(true)
    );
    client
        .perform(node(&tree, "Enabled", "check_box")?.id, Action::Toggle)
        .context("toggle fixture checkbox")?;
    let tree = snapshot(&client, &window)?;
    assert_eq!(
        node(&tree, "Enabled", "check_box")?.state.toggled,
        Some(true)
    );

    let expander = tree
        .root
        .walk()
        .find(|node| node.name == "Details" && node.state.expanded.is_some())
        .ok_or_else(|| anyhow::anyhow!("missing expander"))?;
    client
        .perform(expander.id, Action::Expand)
        .context("expand fixture details")?;
    let tree = snapshot(&client, &window)?;
    let expander = tree
        .root
        .walk()
        .find(|node| node.name == "Details" && node.state.expanded == Some(true))
        .ok_or_else(|| anyhow::anyhow!("expander did not expand"))?;
    client
        .perform(expander.id, Action::Collapse)
        .context("collapse fixture details")?;
    let tree = snapshot(&client, &window)?;
    let item = node(&tree, "Second item", "list_item")?;
    client
        .perform(item.id, Action::Select)
        .context("select fixture list item")?;
    // Some AT-SPI providers do not expose scrolling for an already-visible item.
    match client.perform(item.id, Action::ScrollIntoView) {
        Ok(()) | Err(Error::Unsupported(_)) => {}
        Err(error) => {
            return Err(anyhow::Error::from(error).context("scroll fixture list item into view"));
        }
    }
    let tree = snapshot(&client, &window)?;
    assert_eq!(
        node(&tree, "Second item", "list_item")?.state.selected,
        Some(true)
    );
    assert!(
        tree.root
            .walk()
            .any(|node| node.name == "Details" && node.state.expanded == Some(false))
    );
    let clipped = client.snapshot(
        WindowTarget::Window(window.id),
        SnapshotOptions {
            max_depth: 0,
            max_nodes: 1,
        },
    )?;
    assert_eq!(clipped.root.walk().count(), 1);
    assert!(clipped.truncated);
    let pointer_after = Command::new("xdotool")
        .args(["getmouselocation", "--shell"])
        .output()?
        .stdout;
    assert_eq!(
        pointer_before, pointer_after,
        "control actions must not move the pointer"
    );

    assert!(
        Command::new("xdotool")
            .args(["windowminimize", &window.id.0.to_string()])
            .status()?
            .success()
    );
    let started = Instant::now();
    loop {
        if list_windows()?
            .into_iter()
            .any(|w| w.id == window.id && w.is_minimized == Some(true))
        {
            break;
        }
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "minimized window was not retained"
        );
        thread::sleep(Duration::from_millis(20));
    }
    Ok(())
}

#[test]
#[ignore = "requires an isolated Xvfb display with XInput2 and xdotool"]
fn xtest_input_is_filtered_without_updating_hardware_time() -> anyhow::Result<()> {
    let monitor = InputMonitor::start()?;
    assert_eq!(monitor.mode(), InputMode::NativeEvents);
    let before = monitor.statistics();
    assert!(
        Command::new("xdotool")
            .args(["mousemove", "150", "120", "click", "1", "key", "a"])
            .status()?
            .success()
    );
    let started = Instant::now();
    while monitor.statistics().injected_events == before.injected_events
        && started.elapsed() < Duration::from_secs(3)
    {
        thread::sleep(Duration::from_millis(10));
    }
    thread::sleep(Duration::from_millis(100));
    let after = monitor.statistics();
    assert!(monitor.is_active(), "{:?}", after.failure);
    assert!(
        after.injected_events > before.injected_events,
        "XTest raw events must be observed and rejected: {after:?}"
    );
    assert_eq!(after.last_input, before.last_input);
    assert_eq!(after.hardware_events, before.hardware_events);
    assert!(
        monitor.try_recv().is_err(),
        "injected events must not reach the hardware stream"
    );
    println!(
        "rejected {} injected events; hardware time unchanged",
        after.injected_events - before.injected_events
    );
    Ok(())
}

#[test]
#[ignore = "run in a separate process with DBUS_SESSION_BUS_ADDRESS pointing to a nonexistent socket"]
fn missing_atspi_bus_is_unavailable() {
    assert!(matches!(Accessibility::new(), Err(Error::Unavailable(_))));
}
