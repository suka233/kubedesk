#![cfg(all(
    feature = "native",
    any(target_os = "linux", target_os = "macos", target_os = "windows")
))]

use kd_capture::{CaptureOptions, PixelFormat, default_capturer};
use std::time::{Duration, Instant};

#[test]
#[ignore = "requires an interactive desktop"]
fn lists_current_displays() {
    let displays = default_capturer().unwrap().displays().unwrap();
    assert!(!displays.is_empty());
    for display in displays {
        assert!(!display.id.is_empty());
        assert!(display.width > 0 && display.height > 0 && display.scale_factor > 0.0);
    }
}

#[tokio::test]
#[ignore = "requires an interactive desktop and screen-recording authorization"]
async fn captures_a_frame_with_physical_display_dimensions() {
    let mut capture = default_capturer().unwrap();
    for display in capture.displays().unwrap() {
        for format in [PixelFormat::Bgra, PixelFormat::Nv12, PixelFormat::I420] {
            let mut frames = capture
                .start(
                    &display.id,
                    CaptureOptions {
                        preferred_format: format,
                        ..Default::default()
                    },
                )
                .unwrap();
            let frame = tokio::time::timeout(Duration::from_secs(10), frames.recv())
                .await
                .unwrap()
                .unwrap();
            frame.validate().unwrap();
            assert_eq!((frame.width, frame.height), (display.width, display.height));
            assert!(frame.timestamp <= Instant::now());
            capture.stop().unwrap();
        }
    }
}

#[tokio::test]
#[ignore = "requires an isolated graphical desktop"]
async fn two_native_sources_on_one_output() {
    let mut first = default_capturer().unwrap();
    let mut second = default_capturer().unwrap();
    let display = first.displays().unwrap().into_iter().next().unwrap();
    let mut frames = first.start(&display.id, CaptureOptions::default()).unwrap();
    let frame = tokio::time::timeout(Duration::from_secs(10), frames.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!((frame.width, frame.height), (display.width, display.height));

    let competing = second.start(&display.id, CaptureOptions::default());
    #[cfg(windows)]
    {
        let Err(kd_capture::CaptureError::Platform(error)) = competing else {
            panic!("DXGI accepted two independent captures of the same output");
        };
        println!("second DXGI duplication was rejected: {error}");
    }
    #[cfg(not(windows))]
    {
        let mut competing = competing.unwrap();
        let frame = tokio::time::timeout(Duration::from_secs(10), competing.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!((frame.width, frame.height), (display.width, display.height));
    }
    second.stop().unwrap();
    first.stop().unwrap();
}
