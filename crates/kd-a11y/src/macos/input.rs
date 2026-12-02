use crate::{
    input::{Origin, Recorder},
    *,
};
use core_foundation::runloop::{CFRunLoop, kCFRunLoopDefaultMode};
use core_graphics::event::{
    CGEventTap, CGEventTapLocation, CGEventTapOptions, CGEventTapPlacement, CGEventType,
    CallbackResult, EventField,
};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGEventSourceSecondsSinceLastEventType(state: i32, event_type: u32) -> f64;
    fn CGEventTapIsEnabled(tap: core_foundation::mach_port::CFMachPortRef) -> bool;
}

fn classify(state: i64, pid: i64) -> Origin {
    // HID system state is 1. A user-space event posted with a HID state source
    // still carries its posting process ID, and must not count as human input.
    if pid > 0 || state != 1 {
        Origin::Injected
    } else if pid == 0 {
        Origin::Hardware
    } else {
        Origin::Unknown
    }
}

pub(crate) fn watch_input(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
) {
    watch_input_with_fallback(recorder, stop, ready, true);
}

pub(crate) fn watch_native_input(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
) {
    watch_input_with_fallback(recorder, stop, ready, false);
}

fn watch_input_with_fallback(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
    allow_idle_polling: bool,
) {
    // SAFETY: The preflight takes no arguments and does not prompt.
    if !unsafe { super::CGPreflightListenEventAccess() } {
        unavailable(recorder, stop, ready, allow_idle_polling);
        return;
    }
    let callback_recorder = recorder.clone();
    let events = vec![
        CGEventType::KeyDown,
        CGEventType::KeyUp,
        CGEventType::FlagsChanged,
        CGEventType::LeftMouseDown,
        CGEventType::LeftMouseUp,
        CGEventType::RightMouseDown,
        CGEventType::RightMouseUp,
        CGEventType::OtherMouseDown,
        CGEventType::OtherMouseUp,
        CGEventType::MouseMoved,
        CGEventType::LeftMouseDragged,
        CGEventType::RightMouseDragged,
        CGEventType::OtherMouseDragged,
        CGEventType::ScrollWheel,
    ];
    let tap = CGEventTap::new(
        CGEventTapLocation::HID,
        CGEventTapPlacement::HeadInsertEventTap,
        CGEventTapOptions::ListenOnly,
        events,
        move |_, kind, event| {
            let kind = match kind {
                CGEventType::KeyDown | CGEventType::KeyUp | CGEventType::FlagsChanged => {
                    InputKind::Keyboard
                }
                CGEventType::LeftMouseDown
                | CGEventType::LeftMouseUp
                | CGEventType::RightMouseDown
                | CGEventType::RightMouseUp
                | CGEventType::OtherMouseDown
                | CGEventType::OtherMouseUp => InputKind::Button,
                CGEventType::ScrollWheel => InputKind::Scroll,
                CGEventType::MouseMoved
                | CGEventType::LeftMouseDragged
                | CGEventType::RightMouseDragged
                | CGEventType::OtherMouseDragged => InputKind::Motion,
                _ => return CallbackResult::Keep,
            };
            callback_recorder.record(
                classify(
                    event.get_integer_value_field(EventField::EVENT_SOURCE_STATE_ID),
                    event.get_integer_value_field(EventField::EVENT_SOURCE_UNIX_PROCESS_ID),
                ),
                kind,
            );
            CallbackResult::Keep
        },
    );
    match tap {
        Ok(tap) => {
            let source = match tap.mach_port().create_runloop_source(0) {
                Ok(source) => source,
                Err(()) => {
                    let _ = ready.send(Err(Error::Platform(
                        "event tap run-loop source unavailable".into(),
                    )));
                    return;
                }
            };
            let run_loop = CFRunLoop::get_current();
            // SAFETY: The run-loop mode is a static CFString owned by Core Foundation.
            let mode = unsafe { kCFRunLoopDefaultMode };
            run_loop.add_source(&source, mode);
            tap.enable();
            // SAFETY: The retained Mach port is valid until tap is dropped.
            if !unsafe { CGEventTapIsEnabled(tap.mach_port().as_concrete_TypeRef()) } {
                run_loop.remove_source(&source, mode);
                drop(tap);
                unavailable(recorder, stop, ready, allow_idle_polling);
                return;
            }
            if ready.send(Ok(InputMode::NativeEvents)).is_err() {
                return;
            }
            while !stop.load(Ordering::Acquire) {
                CFRunLoop::run_in_mode(mode, Duration::from_millis(50), false);
                // SAFETY: The tap's retained Mach port remains valid in this loop.
                if !unsafe { CGEventTapIsEnabled(tap.mach_port().as_concrete_TypeRef()) } {
                    tap.enable();
                    if !unsafe { CGEventTapIsEnabled(tap.mach_port().as_concrete_TypeRef()) } {
                        recorder.fail(Error::PermissionDenied("macOS event tap was disabled"));
                        break;
                    }
                }
            }
            run_loop.remove_source(&source, mode);
        }
        Err(()) => {
            unavailable(recorder, stop, ready, allow_idle_polling);
        }
    }
}

use core_foundation::base::TCFType;

fn unavailable(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
    allow_idle_polling: bool,
) {
    if allow_idle_polling {
        tracing::debug!("event tap unavailable; polling hardware idle time");
        poll_hardware(recorder, stop, ready);
    } else {
        let _ = ready.send(Err(Error::PermissionDenied("macOS input event tap")));
    }
}

fn poll_hardware(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
) {
    if ready.send(Ok(InputMode::HardwareIdlePolling)).is_err() {
        return;
    }
    while !stop.load(Ordering::Acquire) {
        sample_hid(&recorder);
        thread::park_timeout(Duration::from_millis(50));
    }
}

fn sample_hid(recorder: &Recorder) {
    // SAFETY: State 1 is HIDSystemState and u32::MAX is AnyInputEventType.
    let idle = unsafe { CGEventSourceSecondsSinceLastEventType(1, u32::MAX) };
    recorder.sample_idle(idle);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_space_injection_is_filtered_even_with_a_hid_source() {
        assert!(matches!(classify(1, 123), Origin::Injected));
        assert!(matches!(classify(0, 0), Origin::Injected));
        assert!(matches!(classify(-1, 123), Origin::Injected));
        assert!(matches!(classify(1, 0), Origin::Hardware));
        assert!(matches!(classify(1, -1), Origin::Unknown));
    }
}
