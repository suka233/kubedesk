#![cfg(all(windows, feature = "terminal"))]

mod support;

use kd_proto::v1::{CloseReason, Permission};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{FeatureOptions, SessionEnd, TerminalEvent},
};
use std::{
    sync::{Arc, Mutex, mpsc},
    time::Duration,
};
use tokio::task::LocalSet;

async fn command_output(input: &[u8], expected_code: i32) -> Vec<u8> {
    // Also bound test-process shutdown if a regressed ConPTY blocks a reader or close.
    let (done, watchdog) = mpsc::channel();
    std::thread::spawn(move || {
        if watchdog.recv_timeout(Duration::from_secs(20)).is_err() {
            eprintln!("ConPTY test did not complete and clean up within 20 seconds");
            std::process::exit(1);
        }
    });
    let output = LocalSet::new()
        .run_until(async {
            let mut pair = support::pair(Default::default()).await;
            let policy = support::policy(false);
            policy.lock().unwrap().permissions = vec![Permission::Terminal];
            let (host, viewer) = support::authenticate(
                &mut pair,
                policy,
                &Default::default(),
                &Default::default(),
                &[Permission::Terminal],
            )
            .await;
            host.unwrap();
            viewer.unwrap();
            let (host, _) = HostSession::new(
                pair.host,
                support::resources(Arc::new(Mutex::new(Vec::new())), 32, 32),
                Box::new(support::HostUi::default()),
            )
            .unwrap();
            let (host, _) = host.with_features(FeatureOptions::default());
            let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
            let (viewer, features) = viewer.with_features(FeatureOptions::default());
            let host = tokio::task::spawn_local(host.run());
            let viewer = tokio::task::spawn_local(viewer.run());
            let output = tokio::time::timeout(Duration::from_secs(5), async {
                let mut terminal = features.open_terminal("cmd.exe", 24, 80).await.unwrap();
                // Queue resize and input before reading, as a headless CLI does.
                terminal.resize(37, 111).await.unwrap();
                terminal.write(input).await.unwrap();
                let mut output = Vec::new();
                loop {
                    match terminal.read().await.unwrap() {
                        TerminalEvent::Data(bytes) => output.extend(bytes),
                        TerminalEvent::Exit(code) => {
                            assert_eq!(code, expected_code);
                            break;
                        }
                    }
                }
                output
            })
            .await
            .expect("headless ConPTY command must finish within five seconds");
            assert!(!output.windows(4).any(|bytes| bytes == b"\x1b[6n"));
            viewer_handle.close(CloseReason::Normal).await.unwrap();
            assert!(matches!(
                viewer.await.unwrap().unwrap(),
                SessionEnd::Closed(_)
            ));
            assert!(matches!(
                host.await.unwrap().unwrap(),
                SessionEnd::Closed(_)
            ));
            output
        })
        .await;
    done.send(()).unwrap();
    output
}

#[tokio::test]
async fn headless_conpty_outputs_and_exits_without_a_cursor_reply_from_the_viewer() {
    let output = command_output(b"@echo off\recho hello & ver\rcd\rexit\r", 0).await;
    let output = String::from_utf8_lossy(&output);
    assert!(output.contains("hello"), "{output}");
    assert!(output.contains("Microsoft Windows"), "{output}");
    println!("ConPTY output: {output}");
}

#[tokio::test]
async fn conpty_drains_large_output_and_preserves_the_nonzero_exit_code() {
    let output = command_output(
        b"@echo off\rfor /l %i in (1,1,2000) do @echo drain-%i-abcdefghijklmnopqrstuvwxyz\recho final-output\rexit 7\r",
        7,
    )
    .await;
    let output = String::from_utf8_lossy(&output);
    assert!(
        output.len() > 65_536,
        "received only {} bytes",
        output.len()
    );
    assert!(output.contains("drain-2000-abcdefghijklmnopqrstuvwxyz"));
    assert!(output.contains("final-output"));
    println!("ConPTY drained {} bytes; exit code 7", output.len());
}
