#![cfg(any(target_os = "macos", target_os = "windows"))]

use kd_a11y::*;
use std::time::Duration;

#[test]
#[ignore = "requires a logged-in local desktop; records current permission behavior"]
fn native_window_list() -> anyhow::Result<()> {
    let permissions = permissions();
    println!("permissions: {permissions:?}");
    let windows = list_windows()?;
    #[cfg(target_os = "macos")]
    {
        let active_pid = objc2_app_kit::NSWorkspace::sharedWorkspace()
            .frontmostApplication()
            .map(|app| app.processIdentifier() as u32);
        println!(
            "frontmost_pid={active_pid:?} matching_owners={}",
            windows.iter().filter(|w| Some(w.pid) == active_pid).count()
        );
    }
    println!(
        "windows={} foreground={}",
        windows.len(),
        windows.iter().filter(|w| w.is_foreground).count()
    );
    assert!(
        windows
            .iter()
            .all(|w| w.bounds.rect.width > 0 && w.bounds.rect.height > 0)
    );
    Ok(())
}

#[test]
#[ignore = "requires a logged-in local desktop; does not request permission"]
fn native_accessibility_permissions() -> anyhow::Result<()> {
    let permissions = permissions();
    println!("permissions: {permissions:?}");
    let client = Accessibility::new();
    if permissions.accessibility == PermissionStatus::Denied {
        assert!(matches!(client, Err(Error::PermissionDenied(_))));
        println!("accessibility correctly reports permission denied");
    } else {
        let client = client?;
        let tree = client.snapshot(
            WindowTarget::Foreground,
            SnapshotOptions {
                max_depth: 2,
                max_nodes: 100,
            },
        )?;
        println!(
            "nodes={} truncated={}",
            tree.root.walk().count(),
            tree.truncated
        );
    }
    Ok(())
}

#[test]
#[ignore = "requires local input APIs; does not request permission"]
fn native_input_mode() -> anyhow::Result<()> {
    let permissions = permissions();
    println!("permissions: {permissions:?}");
    let monitor = InputMonitor::start()?;
    let _ = monitor.recv_timeout(Duration::from_millis(250));
    println!(
        "input mode={:?} active={} sampled_time={}",
        monitor.mode(),
        monitor.is_active(),
        monitor.statistics().last_input.is_some()
    );
    assert!(monitor.is_active());
    #[cfg(target_os = "macos")]
    if permissions.input_monitoring == PermissionStatus::Denied {
        assert_eq!(monitor.mode(), InputMode::HardwareIdlePolling);
    }
    Ok(())
}
