use objc2::runtime::AnyClass;

use super::*;

/// Captures a small RGBA preview by native window ID. Missing or late images are omitted.
pub fn macos_window_previews(targets: &[WindowTarget]) -> BTreeMap<u64, (u32, u32, Vec<u8>)> {
    const PREVIEW_TIMEOUT: Duration = Duration::from_millis(450);
    const PREVIEW_EDGE: f64 = 240.0;
    const MAX_PREVIEWS: usize = 12;

    let mut previews = BTreeMap::new();
    let Some(manager) = AnyClass::get(c"SCScreenshotManager") else {
        return previews;
    };
    if targets.is_empty() {
        return previews;
    }
    let deadline = Instant::now() + PREVIEW_TIMEOUT;
    let Ok(content) = shareable_content::fresh(PREVIEW_TIMEOUT) else {
        return previews;
    };
    let (sender, receiver) = mpsc::channel();
    // SAFETY: The content and its windows are retained ScreenCaptureKit objects.
    let windows = unsafe { content.windows() };
    for target in targets.iter().take(MAX_PREVIEWS) {
        // SAFETY: Window attributes are read from the retained shareable inventory.
        let Some(window) = windows.iter().find(|window| unsafe {
            u64::from(window.windowID()) == target.id
                && window
                    .owningApplication()
                    .as_ref()
                    .is_some_and(|app| application_pid(app) == target.owner_pid)
        }) else {
            continue;
        };
        // SAFETY: The window is live for these synchronous calls.
        let (filter, size) = unsafe {
            (
                SCContentFilter::initWithDesktopIndependentWindow(
                    SCContentFilter::alloc(),
                    &window,
                ),
                window.frame().size,
            )
        };
        let long_edge = size.width.max(size.height);
        if !long_edge.is_finite() || long_edge <= 0.0 {
            continue;
        }
        let scale = (PREVIEW_EDGE / long_edge).min(1.0);
        let width = (size.width * scale).round().clamp(1.0, PREVIEW_EDGE) as usize;
        let height = (size.height * scale).round().clamp(1.0, PREVIEW_EDGE) as usize;
        let config = stream_configuration(width, height, CaptureOptions::default());
        let id = target.id;
        let sender = sender.clone();
        let completed = RcBlock::new(move |image: *mut CGImage, _error: *mut NSError| {
            // SAFETY: ScreenCaptureKit retains the image until the callback returns.
            let image =
                unsafe { image.as_ref() }.and_then(|image| rgba_image(image, width, height).ok());
            if let Some(rgba) = image {
                let _ = sender.send((id, (width as u32, height as u32, rgba)));
            }
        });
        // SAFETY: Runtime lookup checks availability of the macOS 14 screenshot class.
        // The framework copies the completion block before returning.
        unsafe {
            let _: () = msg_send![
                manager, captureImageWithFilter: &*filter,
                configuration: &*config, completionHandler: &*completed
            ];
        }
    }
    drop(sender);
    while let Ok((id, preview)) =
        receiver.recv_timeout(deadline.saturating_duration_since(Instant::now()))
    {
        previews.insert(id, preview);
    }
    previews
}
