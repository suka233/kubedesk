use crate::{
    input::{Origin, Recorder},
    *,
};
use ::windows::{
    Win32::{
        Foundation::{LPARAM, LRESULT, WPARAM},
        System::LibraryLoader::GetModuleHandleW,
        UI::Input::KeyboardAndMouse::{GetLastInputInfo, LASTINPUTINFO},
        UI::WindowsAndMessaging::*,
    },
    core::PCWSTR,
};
use std::{
    cell::RefCell,
    collections::VecDeque,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};

thread_local! { static RECORDER: RefCell<Option<Recorder>> = const { RefCell::new(None) }; }
thread_local! { static HOOK_TICKS: RefCell<VecDeque<u32>> = const { RefCell::new(VecDeque::new()) }; }

fn remember_tick(tick: u32) {
    HOOK_TICKS.with(|ticks| {
        let mut ticks = ticks.borrow_mut();
        if ticks.back() != Some(&tick) {
            ticks.push_back(tick);
            if ticks.len() > 256 {
                ticks.pop_front();
            }
        }
    });
}

fn input_tick() -> Result<u32> {
    let mut info = LASTINPUTINFO {
        cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32,
        dwTime: 0,
    };
    // SAFETY: correctly sized writable record. This query is session-local.
    if unsafe { GetLastInputInfo(&mut info) }.as_bool() {
        Ok(info.dwTime)
    } else {
        Err(Error::Unavailable(
            "Windows input state is unavailable".into(),
        ))
    }
}

fn unattributed_tick(previous: u32, current: u32, observed: &VecDeque<u32>) -> bool {
    // These are opaque event ticks, not a monotonic clock. SendInput may supply
    // its own tick and desktop processing can lag the low-level hook callbacks.
    current != previous && !observed.contains(&current)
}

struct Hook(HHOOK);
impl Drop for Hook {
    fn drop(&mut self) {
        // SAFETY: The hook was registered on this thread and is unhooked exactly once.
        let _ = unsafe { UnhookWindowsHookEx(self.0) };
    }
}

fn keyboard_origin(flags: KBDLLHOOKSTRUCT_FLAGS) -> Origin {
    if flags.0 & (LLKHF_INJECTED.0 | LLKHF_LOWER_IL_INJECTED.0) != 0 {
        Origin::Injected
    } else {
        Origin::Hardware
    }
}

fn mouse_origin(flags: u32) -> Origin {
    if flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED) != 0 {
        Origin::Injected
    } else {
        Origin::Hardware
    }
}

unsafe extern "system" fn keyboard(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && lparam.0 != 0 {
        // SAFETY: WH_KEYBOARD_LL guarantees a KBDLLHOOKSTRUCT for HC_ACTION.
        let event = unsafe { &*(lparam.0 as *const KBDLLHOOKSTRUCT) };
        remember_tick(event.time);
        RECORDER.with(|recorder| {
            if let Some(recorder) = recorder.borrow().as_ref() {
                recorder.record(keyboard_origin(event.flags), InputKind::Keyboard);
            }
        });
    }
    // SAFETY: Listener always forwards the unmodified native event to the hook chain.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

unsafe extern "system" fn mouse(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && lparam.0 != 0 {
        // SAFETY: WH_MOUSE_LL guarantees a MSLLHOOKSTRUCT for HC_ACTION.
        let event = unsafe { &*(lparam.0 as *const MSLLHOOKSTRUCT) };
        remember_tick(event.time);
        let kind = match wparam.0 as u32 {
            WM_MOUSEMOVE => Some(InputKind::Motion),
            WM_MOUSEWHEEL | WM_MOUSEHWHEEL => Some(InputKind::Scroll),
            WM_LBUTTONDOWN | WM_LBUTTONUP | WM_RBUTTONDOWN | WM_RBUTTONUP | WM_MBUTTONDOWN
            | WM_MBUTTONUP | WM_XBUTTONDOWN | WM_XBUTTONUP => Some(InputKind::Button),
            _ => None,
        };
        RECORDER.with(|recorder| {
            if let Some(recorder) = recorder.borrow().as_ref() {
                recorder.record(
                    if kind.is_some() {
                        mouse_origin(event.flags)
                    } else {
                        Origin::Unknown
                    },
                    kind.unwrap_or(InputKind::Activity),
                );
            }
        });
    }
    // SAFETY: Listen-only behavior; never suppress or alter the original input.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

pub(crate) fn watch_input(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
) {
    RECORDER.with(|slot| *slot.borrow_mut() = Some(recorder.clone()));
    // SAFETY: Callbacks are static functions in this module; hooks are owned by
    // the worker, whose message loop services callbacks until both hooks drop.
    let hooks = unsafe {
        (|| -> Result<(Hook, Hook)> {
            let module = GetModuleHandleW(PCWSTR::null()).map_err(super::native_error)?;
            let keyboard = Hook(
                SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard), Some(module.into()), 0)
                    .map_err(super::native_error)?,
            );
            let mouse = Hook(
                SetWindowsHookExW(WH_MOUSE_LL, Some(mouse), Some(module.into()), 0)
                    .map_err(super::native_error)?,
            );
            Ok((keyboard, mouse))
        })()
    };
    let hooks = match hooks {
        Ok(hooks) => hooks,
        Err(error) => {
            let _ = ready.send(Err(error));
            RECORDER.with(|s| s.borrow_mut().take());
            return;
        }
    };
    let mut previous = match input_tick() {
        Ok(tick) => tick,
        Err(error) => {
            let _ = ready.send(Err(error));
            return;
        }
    };
    if ready.send(Ok(InputMode::NativeEvents)).is_err() {
        return;
    }
    let mut message = MSG::default();
    while !stop.load(Ordering::Acquire) {
        // SAFETY: message is writable; messages are dispatched on their owning thread.
        unsafe {
            while PeekMessageW(&mut message, None, 0, 0, PM_REMOVE).as_bool() {
                if message.message == WM_QUIT {
                    recorder.fail(Error::Unavailable("input message loop closed".into()));
                    return;
                }
                let _ = TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        }
        match input_tick() {
            Ok(current) => {
                if HOOK_TICKS.with(|ticks| unattributed_tick(previous, current, &ticks.borrow())) {
                    recorder.unattributed();
                }
                previous = current;
            }
            Err(error) => {
                recorder.fail(error);
                return;
            }
        }
        thread::park_timeout(Duration::from_millis(5));
    }
    drop(hooks);
    RECORDER.with(|slot| slot.borrow_mut().take());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn event_ticks_allow_lag_nonmonotonic_injection_and_wrap() {
        let observed = VecDeque::from([100, 90, 0]);
        assert!(!unattributed_tick(100, 90, &observed));
        assert!(!unattributed_tick(u32::MAX, 0, &observed));
        assert!(!unattributed_tick(9, 9, &VecDeque::new()));
        assert!(unattributed_tick(100, 89, &observed));
        assert!(unattributed_tick(u32::MAX, 0, &VecDeque::new()));
    }

    #[test]
    fn injected_flags_cover_same_and_lower_integrity_injection() {
        assert!(matches!(keyboard_origin(LLKHF_INJECTED), Origin::Injected));
        assert!(matches!(
            keyboard_origin(LLKHF_LOWER_IL_INJECTED),
            Origin::Injected
        ));
        assert!(matches!(mouse_origin(LLMHF_INJECTED), Origin::Injected));
        assert!(matches!(mouse_origin(0), Origin::Hardware));
    }
}
