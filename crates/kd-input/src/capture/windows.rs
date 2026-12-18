use std::{
    cell::Cell,
    mem::MaybeUninit,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    ptr,
    sync::mpsc::TryRecvError,
    time::{Duration, Instant},
};

use windows_sys::Win32::{
    Foundation::*,
    Security::{
        GetSidSubAuthority, GetSidSubAuthorityCount, GetTokenInformation, IsValidSid,
        SECURITY_MAX_SID_SIZE, TOKEN_MANDATORY_LABEL, TOKEN_QUERY, TokenIntegrityLevel,
    },
    System::{
        LibraryLoader::GetModuleHandleW,
        RemoteDesktop::{
            NOTIFY_FOR_THIS_SESSION, WTSRegisterSessionNotification,
            WTSUnRegisterSessionNotification,
        },
        StationsAndDesktops::{
            CloseDesktop, DESKTOP_READOBJECTS, GetUserObjectInformationW, OpenInputDesktop,
            UOI_NAME,
        },
        Threading::{
            GetCurrentProcess, GetCurrentProcessId, OpenProcess, OpenProcessToken,
            PROCESS_QUERY_LIMITED_INFORMATION,
        },
    },
    UI::{
        Input::{
            GetRawInputData, GetRegisteredRawInputDevices, KeyboardAndMouse::*,
            MOUSE_MOVE_ABSOLUTE, RAWINPUT, RAWINPUTDEVICE, RAWINPUTHEADER, RID_INPUT,
            RIDEV_INPUTSINK, RIDEV_REMOVE, RIM_TYPEMOUSE, RegisterRawInputDevices,
        },
        WindowsAndMessaging::*,
    },
};

use super::*;
use crate::mapping::{ScanPrefix, WindowsScanCode};

const PROBE_TAG: usize = 0x4b44_4850;
const BOTH_HOOKS: u8 = 0b11;
const POLL: Duration = Duration::from_millis(12);
const STARTUP_PROBE_TIMEOUT: Duration = Duration::from_millis(150);
const PROBE_INTERVAL: Duration = Duration::from_millis(250);
const CLASS: &[u16] = &[
    75, 100, 73, 110, 112, 117, 116, 67, 97, 112, 116, 117, 114, 101, 0,
];
const MODIFIERS: [u16; 8] = [
    VK_LCONTROL,
    VK_LSHIFT,
    VK_LMENU,
    VK_LWIN,
    VK_RCONTROL,
    VK_RSHIFT,
    VK_RMENU,
    VK_RWIN,
];

fn desktop_locked() -> bool {
    // SAFETY: The current input desktop handle is only queried, never attached to the worker.
    unsafe {
        let desktop = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS);
        if desktop.is_null() {
            return true;
        }
        let mut name = [0u16; 128];
        let mut used = 0;
        let ok = GetUserObjectInformationW(
            desktop,
            UOI_NAME,
            name.as_mut_ptr().cast(),
            size_of_val(&name) as u32,
            &mut used,
        ) != 0;
        CloseDesktop(desktop);
        let end = name.iter().position(|ch| *ch == 0).unwrap_or(name.len());
        !ok || !String::from_utf16_lossy(&name[..end]).eq_ignore_ascii_case("Default")
    }
}

fn integrity_level(process: HANDLE) -> Option<u32> {
    #[repr(C)]
    struct IntegrityLabel {
        label: TOKEN_MANDATORY_LABEL,
        sid: [u8; SECURITY_MAX_SID_SIZE as usize],
    }

    // SAFETY: The process handle is live. The aligned buffer has space for the
    // returned label and its SID. Only the initialized label and SID are read.
    unsafe {
        let mut token = ptr::null_mut();
        if OpenProcessToken(process, TOKEN_QUERY, &mut token) == 0 {
            return None;
        }
        let token = OwnedHandle::from_raw_handle(token);
        let mut info = MaybeUninit::<IntegrityLabel>::uninit();
        let mut used = 0;
        if GetTokenInformation(
            token.as_raw_handle(),
            TokenIntegrityLevel,
            info.as_mut_ptr().cast(),
            size_of::<IntegrityLabel>() as u32,
            &mut used,
        ) == 0
        {
            return None;
        }
        let sid = (*info.as_ptr()).label.Label.Sid;
        if IsValidSid(sid) == 0 {
            return None;
        }
        let last = (*GetSidSubAuthorityCount(sid)).checked_sub(1)?;
        Some(*GetSidSubAuthority(sid, u32::from(last)))
    }
}

fn foreground_blocks_input() -> bool {
    // SAFETY: The PID out-parameter is valid. OpenProcess returns an owned handle
    // on success, and GetCurrentProcess returns a borrowed pseudo-handle.
    unsafe {
        let window = GetForegroundWindow();
        if window.is_null() {
            return false;
        }
        let mut pid = 0;
        if GetWindowThreadProcessId(window, &mut pid) == 0 {
            return true;
        }
        if pid == GetCurrentProcessId() {
            return false;
        }
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return true;
        }
        let process = OwnedHandle::from_raw_handle(process);
        integrity_level(process.as_raw_handle())
            .zip(integrity_level(GetCurrentProcess()))
            .is_none_or(|(foreground, own)| foreground > own)
    }
}

pub(super) fn status() -> Status {
    Status {
        secure_input: foreground_blocks_input(),
        ..service_status()
    }
}

pub(super) fn service_status() -> Status {
    Status {
        supported: true,
        permission: Permission::NotApplicable,
        secure_input: false,
        locked: desktop_locked(),
    }
}

fn down(vk: u16) -> bool {
    // SAFETY: Read-only query of a virtual key in the interactive session.
    unsafe { GetAsyncKeyState(i32::from(vk)) < 0 }
}

pub(super) fn cursor() -> Option<Cursor> {
    let mut point = POINT::default();
    // SAFETY: The out-parameter is writable for a POINT.
    if unsafe { GetPhysicalCursorPos(&mut point) } == 0 {
        return None;
    }
    let modifiers = MODIFIERS
        .into_iter()
        .enumerate()
        .fold(0, |mask, (i, vk)| mask | (u8::from(down(vk)) << i));
    let switch_slot = (0..4)
        .find(|i| down(u16::from(b'1') + i))
        .and_then(|i| shortcut(HidUsage::keyboard(0x1e + i), modifiers));
    let dragging = [VK_LBUTTON, VK_RBUTTON, VK_MBUTTON, VK_XBUTTON1, VK_XBUTTON2]
        .into_iter()
        .any(down);
    Some(Cursor {
        point: Point {
            x: f64::from(point.x),
            y: f64::from(point.y),
        },
        modifiers,
        switch_slot,
        dragging,
    })
}

struct Hooks<'a> {
    events: &'a Events,
    hotkey: Hotkey,
    modifiers: Cell<u8>,
    released: Cell<Option<Release>>,
    probes: Cell<u8>,
    consumed_slots: Cell<u8>,
}

thread_local! {
    static HOOKS: Cell<*const ()> = const { Cell::new(ptr::null()) };
}

fn with_hooks<T>(call: impl FnOnce(&Hooks<'_>) -> T) -> Option<T> {
    HOOKS.with(|slot| {
        let context = slot.get();
        // SAFETY: The slot is populated only on the hook thread. Both hooks are
        // uninstalled before the borrowed state leaves the thread's stack.
        (!context.is_null()).then(|| call(unsafe { &*context.cast() }))
    })
}

impl Hooks<'_> {
    fn send(&self, event: Event) {
        if let Err(reason) = self.events.push(event) {
            tracing::warn!("KVM capture lost: input queue full");
            self.released.set(Some(reason));
        }
    }

    fn keyboard(&self, key: &KBDLLHOOKSTRUCT, message: u32) -> bool {
        if key.dwExtraInfo == PROBE_TAG {
            self.probes.set(self.probes.get() | 1);
            return true;
        }
        if key.dwExtraInfo == INJECTED_TAG as usize || self.released.get().is_some() {
            return false;
        }
        let down = matches!(message, WM_KEYDOWN | WM_SYSKEYDOWN);
        let scan = WindowsScanCode {
            code: key.scanCode as u8,
            prefix: if key.vkCode == u32::from(VK_PAUSE) {
                ScanPrefix::E1
            } else if key.flags & LLKHF_EXTENDED != 0 {
                ScanPrefix::E0
            } else {
                ScanPrefix::None
            },
        };
        let Some(usage) = mapping::windows_scan_to_hid(scan)
            .or_else(|| mapping::windows_vk_to_hid(key.vkCode as u16))
        else {
            return true;
        };
        let old = self.modifiers.get();
        let mask = if usage.is_modifier() {
            1 << (usage.usage() - 0xe0)
        } else {
            0
        };
        let modifiers = if down { old | mask } else { old & !mask };
        self.modifiers.set(modifiers);
        if down && self.hotkey.matches(usage, modifiers) {
            self.released.set(Some(Release::Hotkey));
            return true;
        }
        if usage.page() == 7 && (0x1e..=0x21).contains(&usage.usage()) {
            let bit = 1 << (usage.usage() - 0x1e);
            let slots = self.consumed_slots.get();
            if slots & bit != 0 {
                if !down {
                    self.consumed_slots.set(slots & !bit);
                }
                return true;
            }
            if down && let Some(slot) = shortcut(usage, modifiers) {
                self.consumed_slots.set(slots | bit);
                self.send(Event::Switch(slot));
                return true;
            }
        }
        let prefix = match scan.prefix {
            ScanPrefix::None => 0,
            ScanPrefix::E0 => 0xe000,
            ScanPrefix::E1 => 0xe100,
        };
        self.send(Event::Key {
            usage,
            down,
            modifiers,
            scan_code: key.scanCode | prefix,
            virtual_key: key.vkCode,
            character: None,
        });
        true
    }

    fn mouse(&self, mouse: &MSLLHOOKSTRUCT, message: u32) -> bool {
        if mouse.dwExtraInfo == PROBE_TAG {
            self.probes.set(self.probes.get() | 2);
            return true;
        }
        if mouse.dwExtraInfo == INJECTED_TAG as usize || self.released.get().is_some() {
            return false;
        }
        let data = (mouse.mouseData >> 16) as u16;
        let button = match message {
            WM_LBUTTONDOWN | WM_LBUTTONUP => Some(MouseButton::Left),
            WM_RBUTTONDOWN | WM_RBUTTONUP => Some(MouseButton::Right),
            WM_MBUTTONDOWN | WM_MBUTTONUP => Some(MouseButton::Middle),
            WM_XBUTTONDOWN | WM_XBUTTONUP if data == XBUTTON1 => Some(MouseButton::Back),
            WM_XBUTTONDOWN | WM_XBUTTONUP if data == XBUTTON2 => Some(MouseButton::Forward),
            _ => None,
        };
        if let Some(button) = button {
            let down = matches!(
                message,
                WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN
            );
            self.send(Event::Button { button, down });
        } else if matches!(message, WM_MOUSEWHEEL | WM_MOUSEHWHEEL) {
            let lines = f64::from(data as i16) / f64::from(WHEEL_DELTA);
            let (dx, dy) = if message == WM_MOUSEHWHEEL {
                (lines, 0.0)
            } else {
                (0.0, -lines)
            };
            self.send(Event::Wheel {
                dx,
                dy,
                unit: ScrollUnit::Line,
            });
        }
        true
    }
}

unsafe extern "system" fn keyboard_hook(code: i32, message: WPARAM, parameter: LPARAM) -> LRESULT {
    if code >= 0
        && with_hooks(|hooks| {
            // SAFETY: Win32 supplies KBDLLHOOKSTRUCT for actionable keyboard callbacks.
            hooks.keyboard(
                unsafe { &*(parameter as *const KBDLLHOOKSTRUCT) },
                message as u32,
            )
        }) == Some(true)
    {
        return 1;
    }
    // SAFETY: The next hook receives the unchanged Windows callback parameters.
    unsafe { CallNextHookEx(ptr::null_mut(), code, message, parameter) }
}

unsafe extern "system" fn mouse_hook(code: i32, message: WPARAM, parameter: LPARAM) -> LRESULT {
    if code >= 0
        && with_hooks(|hooks| {
            // SAFETY: Win32 supplies MSLLHOOKSTRUCT for actionable mouse callbacks.
            hooks.mouse(
                unsafe { &*(parameter as *const MSLLHOOKSTRUCT) },
                message as u32,
            )
        }) == Some(true)
    {
        return 1;
    }
    unsafe { CallNextHookEx(ptr::null_mut(), code, message, parameter) }
}

unsafe extern "system" fn window_proc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        WM_INPUT => {
            let _ = with_hooks(|hooks| {
                if hooks.released.get().is_some() {
                    return;
                }
                let mut raw = RAWINPUT::default();
                let mut size = size_of::<RAWINPUT>() as u32;
                // SAFETY: LPARAM holds the WM_INPUT handle and the aligned buffer is writable.
                let read = unsafe {
                    GetRawInputData(
                        lparam as _,
                        RID_INPUT,
                        ptr::from_mut(&mut raw).cast(),
                        &mut size,
                        size_of::<RAWINPUTHEADER>() as u32,
                    )
                };
                if read == u32::MAX
                    || raw.header.dwType != RIM_TYPEMOUSE
                    || raw.header.hDevice.is_null()
                {
                    return;
                }
                // SAFETY: The header identifies the populated union variant.
                let mouse = unsafe { raw.data.mouse };
                if mouse.usFlags & MOUSE_MOVE_ABSOLUTE == 0
                    && (mouse.lLastX != 0 || mouse.lLastY != 0)
                {
                    hooks.send(Event::Motion {
                        dx: mouse.lLastX,
                        dy: mouse.lLastY,
                    });
                }
            });
        }
        WM_POWERBROADCAST if wparam as u32 == PBT_APMSUSPEND => {
            let _ = with_hooks(|hooks| hooks.released.set(Some(Release::Desktop)));
            return 1;
        }
        WM_WTSSESSION_CHANGE
            if matches!(
                wparam as u32,
                WTS_SESSION_LOCK | WTS_CONSOLE_DISCONNECT | WTS_REMOTE_DISCONNECT
            ) =>
        {
            let _ = with_hooks(|hooks| hooks.released.set(Some(Release::Desktop)));
        }
        _ => {}
    }
    // SAFETY: The system performs default processing, including WM_INPUT cleanup.
    unsafe { DefWindowProcW(window, message, wparam, lparam) }
}

fn raw_target() -> Result<Option<HWND>, std::io::Error> {
    let mut count = 0;
    let size = size_of::<RAWINPUTDEVICE>() as u32;
    // SAFETY: Both calls use the Win32-required structure size and aligned output buffers.
    unsafe {
        if GetRegisteredRawInputDevices(ptr::null_mut(), &mut count, size) == u32::MAX {
            return Err(std::io::Error::last_os_error());
        }
        if count == 0 {
            return Ok(None);
        }
        let mut devices = vec![RAWINPUTDEVICE::default(); count as usize];
        let read = GetRegisteredRawInputDevices(devices.as_mut_ptr(), &mut count, size);
        if read == u32::MAX {
            return Err(std::io::Error::last_os_error());
        }
        Ok(devices
            .iter()
            .take(read as usize)
            .find(|raw| raw.usUsagePage == 1 && raw.usUsage == 2)
            .map(|raw| raw.hwndTarget))
    }
}

fn current_clip() -> Option<RECT> {
    let mut clip = RECT::default();
    // SAFETY: Win32 fills the bounds of an initialized and writable RECT.
    (unsafe { GetClipCursor(&mut clip) } != 0).then_some(clip)
}

fn clip_bounds(rect: RECT) -> (i32, i32, i32, i32) {
    (rect.left, rect.top, rect.right, rect.bottom)
}

struct Grab {
    instance: HINSTANCE,
    window: HWND,
    mouse: HHOOK,
    keyboard: HHOOK,
    registered: bool,
    raw: bool,
    session: bool,
    clip: Option<(RECT, RECT)>,
    hidden: usize,
    anchor: Point,
}

impl Grab {
    fn new(anchor: Point, clip_cursor: bool) -> Result<Self, Error> {
        // SAFETY: Current process module, with a null name selecting the executable.
        let instance = unsafe { GetModuleHandleW(ptr::null()) };
        let mut grab = Self {
            instance,
            window: ptr::null_mut(),
            mouse: ptr::null_mut(),
            keyboard: ptr::null_mut(),
            registered: false,
            raw: false,
            session: false,
            clip: None,
            hidden: 0,
            anchor,
        };
        // SAFETY: Class, window and hooks are used and destroyed only on this thread.
        unsafe {
            let raw_size = size_of::<RAWINPUTDEVICE>() as u32;
            if raw_target()?.is_some() {
                return Err(Error::Busy);
            }
            let class = WNDCLASSW {
                lpfnWndProc: Some(window_proc),
                hInstance: instance,
                lpszClassName: CLASS.as_ptr(),
                ..Default::default()
            };
            if RegisterClassW(&class) == 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            grab.registered = true;
            grab.window = CreateWindowExW(
                0,
                CLASS.as_ptr(),
                ptr::null(),
                WS_POPUP,
                0,
                0,
                0,
                0,
                ptr::null_mut(),
                ptr::null_mut(),
                instance,
                ptr::null(),
            );
            if grab.window.is_null() {
                return Err(std::io::Error::last_os_error().into());
            }
            grab.session =
                WTSRegisterSessionNotification(grab.window, NOTIFY_FOR_THIS_SESSION) != 0;
            let raw = RAWINPUTDEVICE {
                usUsagePage: 1,
                usUsage: 2,
                dwFlags: RIDEV_INPUTSINK,
                hwndTarget: grab.window,
            };
            if RegisterRawInputDevices(&raw, 1, raw_size) == 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            grab.raw = true;
            grab.mouse = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_hook), instance, 0);
            grab.keyboard = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard_hook), instance, 0);
            if grab.mouse.is_null() || grab.keyboard.is_null() {
                return Err(std::io::Error::last_os_error().into());
            }
            if clip_cursor {
                let (x, y) = (anchor.x as i32, anchor.y as i32);
                let rect = RECT {
                    left: x,
                    top: y,
                    right: x.saturating_add(1),
                    bottom: y.saturating_add(1),
                };
                let previous = current_clip().ok_or(Error::Desktop)?;
                if ClipCursor(&rect) == 0 {
                    return Err(std::io::Error::last_os_error().into());
                }
                grab.clip = Some((previous, rect));
            }
            loop {
                grab.hidden += 1;
                if ShowCursor(0) < 0 {
                    break;
                }
            }
        }
        Ok(grab)
    }
}

impl Drop for Grab {
    fn drop(&mut self) {
        // SAFETY: These calls balance only resources successfully acquired by this worker.
        unsafe {
            if !self.keyboard.is_null() {
                UnhookWindowsHookEx(self.keyboard);
            }
            if !self.mouse.is_null() {
                UnhookWindowsHookEx(self.mouse);
            }
            if let Some((previous, installed)) = self.clip
                && current_clip().is_some_and(|clip| clip_bounds(clip) == clip_bounds(installed))
            {
                ClipCursor(&previous);
                SetPhysicalCursorPos(self.anchor.x as i32, self.anchor.y as i32);
            }
            for _ in 0..self.hidden {
                ShowCursor(1);
            }
            if self.raw && raw_target().ok().flatten() == Some(self.window) {
                let raw = RAWINPUTDEVICE {
                    usUsagePage: 1,
                    usUsage: 2,
                    dwFlags: RIDEV_REMOVE,
                    hwndTarget: ptr::null_mut(),
                };
                RegisterRawInputDevices(&raw, 1, size_of::<RAWINPUTDEVICE>() as u32);
            }
            if self.session {
                WTSUnRegisterSessionNotification(self.window);
            }
            if !self.window.is_null() {
                DestroyWindow(self.window);
            }
            if self.registered {
                UnregisterClassW(CLASS.as_ptr(), self.instance);
            }
        }
    }
}

fn probes() -> bool {
    let keyboard = INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: VK_NONAME,
                dwFlags: KEYEVENTF_KEYUP,
                dwExtraInfo: PROBE_TAG,
                ..Default::default()
            },
        },
    };
    let mouse = |dx| INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx,
                dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_MOVE_NOCOALESCE,
                dwExtraInfo: PROBE_TAG,
                ..Default::default()
            },
        },
    };
    // Zero-distance moves can be discarded before reaching the mouse hook.
    let input = [keyboard, mouse(1), mouse(-1)];
    // SAFETY: Each record is initialized for its input type and the hooks consume the probes.
    unsafe {
        SendInput(
            input.len() as u32,
            input.as_ptr(),
            size_of::<INPUT>() as i32,
        ) == input.len() as u32
    }
}

fn release_local_keys() {
    let mut released = [false; 256];
    let mut input = Vec::new();
    for row in mapping::CODE_TABLE {
        let Some(vk) = row.windows_vk else { continue };
        let i = usize::from(vk);
        if i >= released.len() || released[i] || !down(vk) {
            continue;
        }
        let extended = if matches!(
            row.windows_scan,
            Some(WindowsScanCode {
                prefix: ScanPrefix::E0,
                ..
            })
        ) {
            KEYEVENTF_EXTENDEDKEY
        } else {
            0
        };
        input.push(INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: vk,
                    dwFlags: KEYEVENTF_KEYUP | extended,
                    dwExtraInfo: INJECTED_TAG as usize,
                    ..Default::default()
                },
            },
        });
        released[i] = true;
    }
    if !input.is_empty() {
        // SAFETY: All entries are initialized key-up events, tagged to pass our hook.
        unsafe {
            SendInput(
                input.len() as u32,
                input.as_ptr(),
                size_of::<INPUT>() as i32,
            );
        }
    }
}

fn pump_messages(hooks: &Hooks<'_>) {
    let mut msg = MSG::default();
    // SAFETY: Peek and dispatch on the thread that owns the window and hooks.
    // Bound each pass so high-rate mice cannot starve lease or stop checks.
    for _ in 0..128 {
        if unsafe { PeekMessageW(&mut msg, ptr::null_mut(), 0, 0, PM_REMOVE) } == 0 {
            break;
        }
        if msg.message == WM_QUIT {
            hooks.released.set(Some(Release::Desktop));
            break;
        }
        unsafe { DispatchMessageW(&msg) };
        if hooks.released.get().is_some() {
            break;
        }
    }
}

fn wait_for_messages(timeout: Duration) {
    // SAFETY: A bounded wait on the message queue keeps the low-level hooks responsive.
    unsafe {
        MsgWaitForMultipleObjectsEx(
            0,
            ptr::null(),
            timeout.as_millis() as u32,
            QS_ALLINPUT,
            MWMO_INPUTAVAILABLE,
        )
    };
}

fn verify_startup_probe(hooks: &Hooks<'_>) -> Result<(), Error> {
    let deadline = Instant::now() + STARTUP_PROBE_TIMEOUT;
    let sent = probes();
    if sent {
        while Instant::now() < deadline {
            pump_messages(hooks);
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() || hooks.released.get().is_some() {
                break;
            }
            if hooks.probes.get() == BOTH_HOOKS {
                return Ok(());
            }
            wait_for_messages(remaining);
        }
    }
    let released = hooks.released.get();
    let reason = match (sent, released) {
        (false, _) => "probe_send_failed",
        (true, Some(_)) => "capture_released",
        (true, None) => "probe_timeout",
    };
    tracing::info!(
        reason,
        seen = hooks.probes.get(),
        ?released,
        "KVM capture start failed"
    );
    Err(Error::SecureInput)
}

pub(super) fn run(
    settings: Settings,
    events: &Events,
    stop: &Receiver<Option<Point>>,
    ready: SyncSender<Result<(), Error>>,
) {
    let hooks = Hooks {
        events,
        hotkey: settings.hotkey,
        modifiers: Cell::new(settings.modifiers),
        released: Cell::new(None),
        probes: Cell::new(0),
        consumed_slots: Cell::new(0),
    };
    HOOKS.with(|slot| slot.set(ptr::from_ref(&hooks).cast()));
    // A service job can terminate this process without running destructors.
    // Its mouse hook suppresses motion without leaving a global clip behind.
    let mut grab = match Grab::new(settings.anchor, settings.clip_cursor).and_then(|grab| {
        verify_startup_probe(&hooks)?;
        Ok(grab)
    }) {
        Ok(grab) => grab,
        Err(error) => {
            HOOKS.with(|slot| slot.set(ptr::null()));
            let _ = ready.send(Err(error));
            return;
        }
    };
    release_local_keys();
    let _ = ready.send(Ok(()));
    let mut last_probe = Instant::now();
    let mut service_restore = None;
    loop {
        pump_messages(&hooks);
        if hooks.released.get().is_some() {
            break;
        }
        if events.expired() {
            tracing::warn!("KVM capture lost: lease was not renewed");
            hooks.released.set(Some(Release::CaptureLost));
            break;
        }
        if desktop_locked() {
            hooks.released.set(Some(Release::Desktop));
            break;
        }
        if last_probe.elapsed() >= PROBE_INTERVAL {
            last_probe = Instant::now();
            let seen = hooks.probes.replace(0);
            let raw_owned = raw_target().ok().flatten() == Some(grab.window);
            if seen != BOTH_HOOKS || !raw_owned || !probes() {
                tracing::warn!(
                    seen,
                    raw_owned,
                    "KVM capture lost: hook or raw input check failed"
                );
                hooks.released.set(Some(Release::CaptureLost));
                break;
            }
        }
        match stop.try_recv() {
            Ok(restore) => {
                grab.anchor = restore.unwrap_or(settings.anchor);
                if !settings.clip_cursor {
                    service_restore = restore;
                }
                break;
            }
            Err(TryRecvError::Disconnected) => break,
            Err(TryRecvError::Empty) => {}
        }
        wait_for_messages(POLL);
    }
    drop(grab);
    HOOKS.with(|slot| slot.set(ptr::null()));
    if let Some(point) = service_restore
        && !desktop_locked()
    {
        // SAFETY: Capture has released its hooks and the default desktop is active.
        unsafe { SetPhysicalCursorPos(point.x as i32, point.y as i32) };
    }
    if let Some(reason) = hooks.released.get() {
        events.released(reason);
    }
}

// Translation runs on the consumer thread. The hook only records the physical edge.
pub(super) fn translate(event: Event) -> Event {
    let Event::Key {
        usage,
        down: true,
        modifiers,
        scan_code,
        virtual_key,
        ..
    } = event
    else {
        return event;
    };
    if usage.is_modifier() || collapsed(modifiers) & 0b1101 != 0 {
        return event;
    }
    let mut state = [0u8; 256];
    let mut output = [0u16; 4];
    // SAFETY: Reads the foreground thread layout and passes initialized buffers of the required lengths.
    let count = unsafe {
        state[VK_CAPITAL as usize] = (GetKeyState(i32::from(VK_CAPITAL)) & 1) as u8;
        state[VK_SHIFT as usize] = if modifiers & 0x22 != 0 { 0x80 } else { 0 };
        let foreground = GetWindowThreadProcessId(GetForegroundWindow(), ptr::null_mut());
        ToUnicodeEx(
            virtual_key,
            scan_code & 0xff,
            state.as_ptr(),
            output.as_mut_ptr(),
            output.len() as i32,
            4,
            GetKeyboardLayout(foreground),
        )
    };
    let character = if (1..=2).contains(&count) {
        let mut chars = char::decode_utf16(output.into_iter().take(count as usize));
        let first = chars
            .next()
            .and_then(Result::ok)
            .filter(|character| !character.is_control());
        if chars.next().is_none() { first } else { None }
    } else {
        None
    };
    Event::Key {
        usage,
        down: true,
        modifiers,
        scan_code,
        virtual_key,
        character,
    }
}
