use objc2::MainThreadMarker;
use objc2_app_kit::{NSApplication, NSScreen, NSWindowCollectionBehavior};
use objc2_foundation::NSString;

use super::{annotation_filter, match_recovery::dispatch_macos_main, screen_number};
use crate::{AnnotationWindow, CaptureError, Result};

/// Positions an owned window on the selected physical display and excludes it from capture.
/// The caller must keep the returned guard until the window is no longer displaying the session.
pub async fn pin_second_screen_window(title: String, display: u32) -> Result<AnnotationWindow> {
    let (send, receive) = tokio::sync::oneshot::channel();
    dispatch_macos_main(move || {
        let result = (|| {
            let main = MainThreadMarker::new().expect("AppKit queue");
            let app = NSApplication::sharedApplication(main);
            let mut candidates = app
                .windows()
                .into_iter()
                .filter(|window| window.title().to_string() == title);
            let window = candidates
                .next()
                .filter(|_| candidates.next().is_none())
                .ok_or(CaptureError::WindowNotFound)?;
            let key = NSString::from_str("NSScreenNumber");
            let screen = NSScreen::screens(main)
                .into_iter()
                .find(|screen| screen_number(screen, &key) == Some(display))
                .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))?;
            let id = u32::try_from(window.windowNumber())
                .ok()
                .filter(|id| *id != 0)
                .ok_or(CaptureError::WindowNotFound)?;
            let reservation = annotation_filter::reserve_second_screen_window(id);
            let mut behavior = window.collectionBehavior();
            behavior.remove(NSWindowCollectionBehavior::MoveToActiveSpace);
            behavior.insert(
                NSWindowCollectionBehavior::Stationary
                    | NSWindowCollectionBehavior::CanJoinAllSpaces,
            );
            window.setCollectionBehavior(behavior);
            window.setFrame_display(screen.visibleFrame(), false);
            Ok(reservation)
        })();
        let _ = send.send(result);
    });
    let reserved = tokio::time::timeout(std::time::Duration::from_secs(2), receive)
        .await
        .map_err(|_| CaptureError::Timeout("positioning the second screen"))?
        .map_err(|_| CaptureError::WindowNotFound)??;
    tokio::task::spawn_blocking(move || {
        reserved.exclude()?;
        Ok(reserved)
    })
    .await
    .map_err(|_| CaptureError::WindowNotFound)?
}
