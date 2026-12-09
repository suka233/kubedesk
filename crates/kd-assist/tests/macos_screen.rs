#![cfg(all(target_os = "macos", feature = "assist"))]

fn run_probe(probe: &str) {
    // libtest runs tests off the main thread, even with a single test thread.
    let tests = std::env::current_exe().expect("test binary");
    let example = tests
        .parent()
        .and_then(std::path::Path::parent)
        .expect("Cargo profile directory")
        .join("examples/macos_screen_probe");
    let status = std::process::Command::new(example)
        .arg(probe)
        .status()
        .expect("build the macos_screen_probe example before running this test");
    assert!(status.success(), "macOS screen probe failed: {status}");
}

#[test]
#[ignore = "requires an authorized interactive Mac and creates windows on a virtual display"]
fn macos_privacy_capture_excludes_cover() {
    run_probe("privacy");
}

#[test]
#[ignore = "requires an authorized interactive Mac and a manually performed lock/unlock cycle"]
fn macos_virtual_display_lock_probe() {
    run_probe("lock");
}
