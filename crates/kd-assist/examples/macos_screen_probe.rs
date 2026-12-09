#[cfg(not(target_os = "macos"))]
fn main() {}

#[cfg(target_os = "macos")]
fn main() {
    probe::run();
}

#[cfg(target_os = "macos")]
use kd_assist::{Error, Result};

#[cfg(target_os = "macos")]
#[path = "../src/system_macos/privacy/window.rs"]
mod window;

#[cfg(target_os = "macos")]
mod probe {
    use std::{
        cell::RefCell,
        sync::{
            atomic::{AtomicUsize, Ordering},
            mpsc,
        },
        time::{Duration, Instant},
    };

    use dispatch2::DispatchQueue;
    use kd_assist::system::{NativeSystem, SystemBackend};
    use kd_capture::{
        AppWindowCapture, CaptureOptions, Frame, FrameReceiver, LogicalPoint, PermissionStatus,
        VirtualDisplay, WindowTarget, default_capturer, macos_activate_application,
        macos_foreground_application, macos_physical_bounds, permission_status,
        run_macos_accessory,
    };
    use objc2::{
        MainThreadMarker, MainThreadOnly, define_class, msg_send,
        rc::{Retained, autoreleasepool},
    };
    use objc2_app_kit::{
        NSBackingStoreType, NSColor, NSEvent, NSResponder, NSView, NSWindow, NSWindowStyleMask,
    };
    use objc2_core_graphics::{CGEvent, CGEventTapLocation, CGPreflightPostEventAccess};
    use objc2_foundation::{NSObject, NSPoint, NSRect};

    use super::window::{Cover, screens};

    const F18: u16 = 79;
    static RECEIVED_KEYS: AtomicUsize = AtomicUsize::new(0);
    thread_local! {
        static MARKER: RefCell<Option<Retained<NSWindow>>> = const { RefCell::new(None) };
        static COVER: RefCell<Option<Cover>> = const { RefCell::new(None) };
    }

    define_class!(
        // SAFETY: NSView is initialized on the AppKit thread with a valid frame.
        #[unsafe(super(NSView, NSResponder, NSObject))]
        #[name = "KDScreenProbeView"]
        #[thread_kind = MainThreadOnly]
        struct MarkerView;

        impl MarkerView {
            #[unsafe(method(acceptsFirstResponder))]
            fn accepts_first_responder(&self) -> bool { true }

            #[unsafe(method(keyDown:))]
            fn key_down(&self, event: &NSEvent) {
                if event.keyCode() == F18 {
                    RECEIVED_KEYS.fetch_add(1, Ordering::Relaxed);
                }
            }
        }
    );

    pub fn run() {
        let Some(probe) = std::env::args().nth(1) else {
            return;
        };
        assert!(matches!(probe.as_str(), "privacy" | "lock"));
        assert_eq!(
            permission_status(),
            PermissionStatus::Granted,
            "grant Screen Recording permission to the probe's launcher"
        );
        run_macos_accessory(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            runtime.block_on(async move {
                if probe == "privacy" {
                    privacy().await;
                } else {
                    lock().await;
                }
            });
        })
        .unwrap();
    }

    async fn privacy() {
        let display = VirtualDisplay::new_remote(640, 480).unwrap();
        let native_id = display.id();
        assert!(!display.info().unwrap().is_primary);
        assert!(
            !macos_physical_bounds()
                .unwrap()
                .iter()
                .any(|(id, _)| *id == native_id)
        );
        build_marker(native_id, false);
        let id = display.capture_id().unwrap();
        let mut existing = default_capturer().unwrap();
        let mut frames = existing.start(&id, CaptureOptions::default()).unwrap();
        wait_for_marker(&mut frames, 0).await;

        let exclusion = main_call(move |main| {
            let frame = screens(main)[&native_id];
            let cover = Cover::new(main, native_id, frame).unwrap();
            cover.resize(frame);
            let exclusion = cover.exclusion.clone();
            COVER.with_borrow_mut(|slot| *slot = Some(cover));
            exclusion
        });
        autoreleasepool(|_| exclusion.exclude()).unwrap();
        main_call(|_| COVER.with_borrow(|slot| slot.as_ref().unwrap().reveal()));

        show_marker(1);
        wait_for_marker(&mut frames, 1).await;
        println!("Running display capture sees the green marker through the privacy cover");
        let mut fresh = default_capturer().unwrap();
        let mut new_frames = fresh.start(&id, CaptureOptions::default()).unwrap();
        show_marker(2);
        wait_for_marker(&mut new_frames, 2).await;
        println!("New display capture sees the blue marker through the privacy cover");
        main_call(|_| {
            COVER.with_borrow_mut(Option::take);
        });
        drop(exclusion);
        fresh.stop().unwrap();
        existing.stop().unwrap();
        drop_marker();
    }

    async fn lock() {
        let display = VirtualDisplay::new_app_view((640, 480), (640, 480), false).unwrap();
        let pid = std::process::id();
        assert_eq!(
            NativeSystem.macos_screen_locked(),
            Some(false),
            "start the probe unlocked"
        );
        let window_id = build_marker(display.id(), true);
        let info = display.info().unwrap();
        let region = AppWindowCapture {
            excluded_windows: Vec::new(),
            display: display.id(),
            windows: vec![WindowTarget {
                id: window_id,
                owner_pid: pid,
            }],
            origin: LogicalPoint { x: 0.0, y: 0.0 },
            size: (
                f64::from(info.width) / info.scale_factor,
                f64::from(info.height) / info.scale_factor,
            ),
            pixels: (info.width, info.height),
        };
        let _ = macos_activate_application(pid);
        let mut capture = default_capturer().unwrap();
        let mut frames = Some(
            capture
                .start_app_window(&region, CaptureOptions::default())
                .unwrap(),
        );
        let mut changes = NativeSystem.macos_screen_lock_changes().unwrap();
        let mut locked_once = false;
        let mut last_lock = None;
        let mut missing_after_unlock = 0;
        let can_post = CGPreflightPostEventAccess();
        println!("Quartz post-event permission: {can_post}");
        println!("Lock this Mac manually, wait for several samples, then unlock it manually");
        let until = Instant::now() + Duration::from_secs(120);
        let mut marker = 0;
        while Instant::now() < until {
            let locked = NativeSystem.macos_screen_locked();
            let notification = changes.has_changed().unwrap_or(false);
            changes.borrow_and_update();
            let transition = locked != last_lock;
            if transition {
                last_lock = locked;
                let foreground = match macos_foreground_application() {
                    Some(app) if app.pid == pid => "probe",
                    Some(app) if app.name == "loginwindow" => "loginwindow",
                    Some(_) => "other",
                    None => "unavailable",
                };
                println!("locked={locked:?} foreground={foreground} post_f18={can_post}");
                if can_post {
                    // F18 carries no text. Count delivery only to the probe's view.
                    for down in [true, false] {
                        let event = CGEvent::new_keyboard_event(None, F18, down).unwrap();
                        CGEvent::post(CGEventTapLocation::HIDEventTap, Some(&event));
                    }
                }
            }
            locked_once |= locked == Some(true);
            marker = (marker + 1) % 3;
            show_marker(marker);
            if frames.is_none() && locked == Some(false) && locked_once {
                match capture.start_app_window(&region, CaptureOptions::default()) {
                    Ok(receiver) => {
                        println!("SCK probe restarted after unlock");
                        frames = Some(receiver);
                    }
                    Err(error) => println!("SCK probe restart pending: {error}"),
                }
            }
            let observed = if let Some(receiver) = &mut frames {
                let mut different = false;
                let sample = async {
                    while let Some(frame) = receiver.recv().await {
                        if sees_marker(&frame, marker) {
                            return true;
                        }
                        different = true;
                    }
                    false
                };
                match tokio::time::timeout(Duration::from_millis(750), sample).await {
                    Ok(true) => "current-marker",
                    Ok(false) => {
                        frames = None;
                        "stream-ended"
                    }
                    Err(_) if different => "older-or-different-frame",
                    Err(_) => "no-frame",
                }
            } else {
                "stream-ended"
            };
            println!(
                "locked={locked:?} notification={notification} app_draw={marker} sck={observed} app_f18_total={}",
                RECEIVED_KEYS.load(Ordering::Relaxed)
            );
            if locked_once && locked == Some(false) {
                if observed == "current-marker" {
                    capture.stop().unwrap();
                    drop_marker();
                    return;
                }
                missing_after_unlock += 1;
                if missing_after_unlock == 3 && frames.take().is_some() {
                    capture.stop().unwrap();
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        panic!("did not observe both a lock and a current application frame after unlocking");
    }

    fn main_call<T: Send + 'static>(
        work: impl FnOnce(MainThreadMarker) -> T + Send + 'static,
    ) -> T {
        let (done, result) = mpsc::sync_channel(1);
        DispatchQueue::main().exec_async(move || {
            autoreleasepool(|_| {
                let _ = done.send(work(MainThreadMarker::new().unwrap()));
            })
        });
        result
            .recv_timeout(Duration::from_secs(5))
            .expect("AppKit probe main thread")
    }

    fn build_marker(display: u32, key_window: bool) -> u64 {
        let deadline = Instant::now() + Duration::from_secs(3);
        let frame = loop {
            if let Some(frame) = main_call(move |main| screens(main).remove(&display)) {
                break frame;
            }
            assert!(
                Instant::now() < deadline,
                "AppKit did not list the virtual display"
            );
            std::thread::sleep(Duration::from_millis(50));
        };
        main_call(move |main| {
            let style = if key_window {
                NSWindowStyleMask::Titled
            } else {
                NSWindowStyleMask::Borderless
            };
            // SAFETY: AppKit initialization and all access to the fixture occur on the main thread.
            let (window, view): (_, Retained<MarkerView>) = unsafe {
                let window = NSWindow::initWithContentRect_styleMask_backing_defer(
                    NSWindow::alloc(main),
                    frame,
                    style,
                    NSBackingStoreType::Buffered,
                    false,
                );
                window.setReleasedWhenClosed(false);
                let view = msg_send![super(MarkerView::alloc(main).set_ivars(())), initWithFrame: NSRect::new(NSPoint::ZERO, frame.size)];
                (window, view)
            };
            window.setFrame_display(frame, false);
            window.setContentView(Some(&view));
            window.setBackgroundColor(Some(&NSColor::redColor()));
            window.orderFrontRegardless();
            if key_window {
                window.makeKeyAndOrderFront(None);
                assert!(window.makeFirstResponder(Some(&view)));
            }
            let window_id = u64::try_from(window.windowNumber()).expect("marker window number");
            MARKER.with_borrow_mut(|slot| *slot = Some(window));
            window_id
        })
    }

    fn show_marker(channel: usize) {
        main_call(move |_| {
            MARKER.with_borrow(|slot| {
                let color = match channel {
                    0 => NSColor::redColor(),
                    1 => NSColor::greenColor(),
                    _ => NSColor::blueColor(),
                };
                let window = slot.as_ref().unwrap();
                window.setBackgroundColor(Some(&color));
                window.displayIfNeeded();
            });
        });
    }

    fn drop_marker() {
        main_call(|_| {
            MARKER.with_borrow_mut(|slot| {
                if let Some(window) = slot.take() {
                    window.orderOut(None);
                }
            })
        });
    }

    fn sees_marker(frame: &Frame, channel: usize) -> bool {
        let rgba = frame.to_rgba().unwrap();
        let offset =
            ((frame.height as usize / 3) * frame.width as usize + frame.width as usize / 4) * 4;
        rgba[offset..offset + 3]
            .iter()
            .enumerate()
            .all(|(index, &value)| {
                if index == channel {
                    value > 150
                } else {
                    value < 100
                }
            })
    }

    async fn wait_for_marker(frames: &mut FrameReceiver, channel: usize) {
        tokio::time::timeout(Duration::from_secs(8), async {
            loop {
                if sees_marker(
                    &frames.recv().await.expect("capture stream stopped"),
                    channel,
                ) {
                    break;
                }
            }
        })
        .await
        .expect("capture did not show the current marker under the privacy cover");
    }
}
