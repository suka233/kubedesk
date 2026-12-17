use std::{
    marker::PhantomData,
    mem::{size_of, size_of_val},
    ptr,
    rc::Rc,
};

use windows_sys::Win32::{
    Foundation::{CloseHandle, ERROR_ACCESS_DENIED, GetLastError, SetLastError},
    Graphics::Gdi::{
        DEVMODEW, DISPLAY_DEVICE_ATTACHED_TO_DESKTOP, DISPLAY_DEVICE_PRIMARY_DEVICE,
        DISPLAY_DEVICEW, ENUM_CURRENT_SETTINGS, EnumDisplayDevicesW, EnumDisplaySettingsW,
    },
    System::{
        StationsAndDesktops::{
            CloseDesktop, DESKTOP_JOURNALPLAYBACK, DESKTOP_READOBJECTS, DESKTOP_WRITEOBJECTS,
            GetThreadDesktop, HDESK, OpenInputDesktop, SetThreadDesktop,
        },
        Threading::GetCurrentThreadId,
    },
    UI::{
        Input::KeyboardAndMouse::{
            INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYEVENTF_EXTENDEDKEY,
            KEYEVENTF_KEYUP, KEYEVENTF_SCANCODE, KEYEVENTF_UNICODE, MOUSEEVENTF_ABSOLUTE,
            MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, MOUSEEVENTF_MIDDLEDOWN,
            MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE, MOUSEEVENTF_MOVE_NOCOALESCE,
            MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_VIRTUALDESK, MOUSEEVENTF_WHEEL,
            MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, MOUSEINPUT, SendInput, VK_PAUSE,
        },
        WindowsAndMessaging::{
            GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN, SPI_GETWHEELSCROLLCHARS,
            SPI_GETWHEELSCROLLLINES, SetPhysicalCursorPos, SystemParametersInfoW, WHEEL_DELTA,
        },
    },
};

use crate::native::{
    Displays, HeldInput, HeldInputs, WheelAccumulator, windows_pixel_wheel_factor,
};
use crate::{
    DisplayGeometry, HidUsage, InputError, MouseButton, Result, ScrollUnit,
    mapping::{self, ScanPrefix},
};

pub(crate) fn os_error(operation: &'static str) -> InputError {
    InputError::Os {
        operation,
        source: std::io::Error::last_os_error(),
    }
}

pub(crate) fn injection_issue() -> Option<crate::InputIssue> {
    use crate::InputIssue;
    use windows_sys::Win32::{
        Security::{
            GetTokenInformation, TOKEN_ELEVATION, TOKEN_QUERY, TokenElevation, TokenUIAccess,
        },
        System::{
            StationsAndDesktops::{GetUserObjectInformationW, UOI_NAME},
            Threading::{
                GetCurrentProcess, OpenProcess, OpenProcessToken, PROCESS_QUERY_LIMITED_INFORMATION,
            },
        },
        UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId},
    };
    // SAFETY: An owned desktop is only queried and closed, never assigned to this thread.
    unsafe {
        let desktop = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS);
        if desktop.is_null() {
            return (GetLastError() == ERROR_ACCESS_DENIED).then_some(InputIssue::SecureDesktop);
        }
        let mut name = [0u16; 256];
        let mut needed = 0;
        let named = GetUserObjectInformationW(
            desktop,
            UOI_NAME,
            name.as_mut_ptr().cast(),
            size_of_val(&name) as u32,
            &mut needed,
        ) != 0;
        CloseDesktop(desktop);
        if named {
            let end = name.iter().position(|ch| *ch == 0).unwrap_or(name.len());
            if String::from_utf16_lossy(&name[..end]).eq_ignore_ascii_case("Winlogon") {
                return Some(InputIssue::SecureDesktop);
            }
        }
        let mut own = ptr::null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut own) == 0 {
            return None;
        }
        let mut elevated: TOKEN_ELEVATION = std::mem::zeroed();
        let mut ui_access = 0u32;
        let own_known = GetTokenInformation(
            own,
            TokenElevation,
            (&mut elevated as *mut TOKEN_ELEVATION).cast(),
            size_of::<TOKEN_ELEVATION>() as u32,
            &mut needed,
        ) != 0;
        let _ = GetTokenInformation(
            own,
            TokenUIAccess,
            (&mut ui_access as *mut u32).cast(),
            size_of::<u32>() as u32,
            &mut needed,
        );
        CloseHandle(own);
        if !own_known || elevated.TokenIsElevated != 0 || ui_access != 0 {
            return None;
        }
        let mut pid = 0;
        GetWindowThreadProcessId(GetForegroundWindow(), &mut pid);
        if pid == 0 {
            return None;
        }
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return None;
        }
        let mut token = ptr::null_mut();
        let opened = OpenProcessToken(process, TOKEN_QUERY, &mut token) != 0;
        CloseHandle(process);
        if !opened {
            return None;
        }
        let known = GetTokenInformation(
            token,
            TokenElevation,
            (&mut elevated as *mut TOKEN_ELEVATION).cast(),
            size_of::<TOKEN_ELEVATION>() as u32,
            &mut needed,
        ) != 0;
        CloseHandle(token);
        (known && elevated.TokenIsElevated != 0).then_some(InputIssue::ElevatedWindow)
    }
}

/// Restores the calling thread's previous desktop when dropped.
/// The guard cannot move to another thread. No windows or hooks should be
/// created while it is held, since they can prevent restoring the old desktop.
pub struct InputDesktopGuard {
    original: HDESK,
    opened: HDESK,
    _thread: PhantomData<Rc<()>>,
}

impl InputDesktopGuard {
    /// Restores the previous desktop and closes the opened input-desktop handle.
    pub fn restore(mut self) -> Result<()> {
        self.restore_inner()
    }

    fn restore_inner(&mut self) -> Result<()> {
        if self.opened.is_null() {
            return Ok(());
        }
        // SAFETY: Both handles belong to this thread's window station, and
        // `original` is borrowed from GetThreadDesktop on this same thread.
        if unsafe { SetThreadDesktop(self.original) } == 0 {
            return Err(os_error("restore thread desktop"));
        }
        // SAFETY: `opened` is an owned OpenInputDesktop handle and is no longer
        // assigned to this thread. Never close the borrowed original handle.
        if unsafe { CloseDesktop(self.opened) } == 0 {
            return Err(os_error("close input desktop"));
        }
        self.opened = ptr::null_mut();
        Ok(())
    }
}

impl Drop for InputDesktopGuard {
    fn drop(&mut self) {
        if let Err(error) = self.restore_inner() {
            // Closing a desktop that is still assigned to the thread is not
            // allowed. Keep the handle alive if the restore itself failed.
            tracing::warn!(%error, "could not restore or close input desktop");
        }
    }
}

/// Assigns the current input desktop to the calling thread before injection.
///
/// Run on an input worker without windows or hooks. This hook stays within the
/// process's current session and window station; it does not elevate privileges
/// or provide secure-desktop access. The returned guard restores the old desktop.
pub fn switch_to_input_desktop() -> Result<InputDesktopGuard> {
    // SAFETY: GetCurrentThreadId has no preconditions; its desktop handle is borrowed.
    let original = unsafe { GetThreadDesktop(GetCurrentThreadId()) };
    if original.is_null() {
        return Err(os_error("get thread desktop"));
    }
    // SAFETY: Zero flags, non-inheritable access within the calling process's
    // current interactive window station. SendInput fails with ERROR_ACCESS_DENIED
    // unless the thread's desktop handle grants journal playback.
    let access = DESKTOP_READOBJECTS | DESKTOP_WRITEOBJECTS | DESKTOP_JOURNALPLAYBACK;
    let opened = unsafe { OpenInputDesktop(0, 0, access) };
    if opened.is_null() {
        return Err(os_error("open input desktop"));
    }
    // SAFETY: `opened` is a live desktop handle; the OS rejects incompatible
    // windows/hooks, which is surfaced as an error instead of being ignored.
    if unsafe { SetThreadDesktop(opened) } == 0 {
        let error = os_error("set thread desktop");
        // SAFETY: The failed assignment left this owned handle unassigned.
        unsafe { CloseDesktop(opened) };
        return Err(error);
    }
    Ok(InputDesktopGuard {
        original,
        opened,
        _thread: PhantomData,
    })
}

fn send(inputs: &[INPUT]) -> Result<()> {
    let sender = input_route().lock().expect("input route poisoned").clone();
    if let Some(sender) = sender {
        let (reply, result) = std::sync::mpsc::sync_channel(1);
        sender
            .send(BlockCommand::Input(InputBatch(inputs.to_vec()), reply))
            .map_err(|_| block_error("input-block worker ended"))?;
        return result
            .recv_timeout(std::time::Duration::from_secs(5))
            .map_err(|_| block_error("input-block worker timed out"))?;
    }
    send_on_worker(inputs)
}

/// SetThreadDesktop fails with ERROR_BUSY on a thread that owns windows or
/// hooks, which a host with its own UI (or a clipboard listener) easily has.
/// Injection therefore always runs on one dedicated window-less thread.
fn send_on_worker(inputs: &[INPUT]) -> Result<()> {
    type Job = (InputBatch, std::sync::mpsc::SyncSender<Result<()>>);
    static WORKER: std::sync::OnceLock<std::sync::Mutex<Option<std::sync::mpsc::Sender<Job>>>> =
        std::sync::OnceLock::new();
    let worker = WORKER.get_or_init(|| {
        let (sender, jobs) = std::sync::mpsc::channel::<Job>();
        let spawned = std::thread::Builder::new()
            .name("input-inject".into())
            .spawn(move || {
                for (batch, reply) in jobs {
                    let _ = reply.send(send_native(&batch.0));
                }
            });
        std::sync::Mutex::new(spawned.ok().map(|_| sender))
    });
    let Some(sender) = worker.lock().expect("input worker poisoned").clone() else {
        return Err(block_error("input worker could not start"));
    };
    let (reply, result) = std::sync::mpsc::sync_channel(1);
    sender
        .send((InputBatch(inputs.to_vec()), reply))
        .map_err(|_| block_error("input worker ended"))?;
    result
        .recv_timeout(std::time::Duration::from_secs(5))
        .map_err(|_| block_error("input worker timed out"))?
}

fn send_native(inputs: &[INPUT]) -> Result<()> {
    let desktop = switch_to_input_desktop()?;
    // SAFETY: All records are initialized for their INPUT type, and the live
    // contiguous slice has the requested number and exact native struct size.
    let sent = unsafe {
        SetLastError(0);
        SendInput(
            inputs.len() as u32,
            inputs.as_ptr(),
            size_of::<INPUT>() as i32,
        )
    };
    if sent != inputs.len() as u32 {
        // SAFETY: Read immediately after SendInput, before another Win32 call.
        let error_code = unsafe { GetLastError() };
        return Err(InputError::PartialInjection {
            sent,
            expected: inputs.len() as u32,
            error_code,
        });
    }
    desktop.restore()
}

struct InputBatch(Vec<INPUT>);
// SAFETY: INPUT contains only by-value mouse, keyboard and hardware records. dwExtraInfo
// is copied as an integer tag; neither this worker nor SendInput dereferences it.
unsafe impl Send for InputBatch {}
enum BlockCommand {
    Input(InputBatch, std::sync::mpsc::SyncSender<Result<()>>),
    Stop,
}
fn input_route() -> &'static std::sync::Mutex<Option<std::sync::mpsc::Sender<BlockCommand>>> {
    static ROUTE: std::sync::OnceLock<
        std::sync::Mutex<Option<std::sync::mpsc::Sender<BlockCommand>>>,
    > = std::sync::OnceLock::new();
    ROUTE.get_or_init(|| std::sync::Mutex::new(None))
}
fn block_error(message: &str) -> InputError {
    InputError::Os {
        operation: "local input blocking",
        source: std::io::Error::other(message),
    }
}
/// Owns a native input block and the thread that can still inject remote input.
pub struct InputBlock {
    thread: Option<std::thread::JoinHandle<()>>,
}
impl Drop for InputBlock {
    fn drop(&mut self) {
        if let Some(sender) = input_route().lock().expect("input route poisoned").take() {
            let _ = sender.send(BlockCommand::Stop);
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}
/// Blocks local keyboard/mouse while forwarding all authorized injection through the owning
/// thread. Administrator or service privileges are generally required; Ctrl+Alt+Del can unblock.
pub fn block_local_input() -> Result<InputBlock> {
    use std::sync::mpsc;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::BlockInput;
    let mut route = input_route().lock().expect("input route poisoned");
    if route.is_some() {
        return Err(block_error("local input is already blocked"));
    }
    let (sender, commands) = mpsc::channel();
    let (ready, result) = mpsc::sync_channel(1);
    let thread = std::thread::Builder::new()
        .name("input-block".into())
        .spawn(move || {
            let desktop = match switch_to_input_desktop() {
                Ok(desktop) => desktop,
                Err(error) => {
                    let _ = ready.send(Err(error));
                    return;
                }
            };
            // SAFETY: The same thread owns block, all injections and unblock, including failure cleanup.
            unsafe {
                if BlockInput(1) == 0 {
                    let _ = ready.send(Err(os_error("BlockInput")));
                    return;
                }
                if ready.send(Ok(())).is_ok() {
                    while let Ok(command) = commands.recv() {
                        match command {
                            BlockCommand::Input(inputs, reply) => {
                                let _ = reply.send(send_native(&inputs.0));
                            }
                            BlockCommand::Stop => break,
                        }
                    }
                }
                BlockInput(0);
            }
            let _ = desktop.restore();
        })
        .map_err(|source| InputError::Os {
            operation: "start input-block worker",
            source,
        })?;
    result
        .recv_timeout(std::time::Duration::from_secs(5))
        .map_err(|_| block_error("input-block setup timed out"))??;
    *route = Some(sender);
    Ok(InputBlock {
        thread: Some(thread),
    })
}

fn keyboard(scan: u16, vk: u16, flags: u32) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: vk,
                wScan: scan,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: crate::capture::INJECTED_TAG as usize,
            },
        },
    }
}

fn physical_key(hid: HidUsage, down: bool) -> Result<INPUT> {
    let scan = mapping::hid_to_windows_scan(hid).ok_or(InputError::UnsupportedKey(hid))?;
    let mut flags = if down { 0 } else { KEYEVENTF_KEYUP };
    if scan.prefix == ScanPrefix::E1 {
        // SendInput has no E1 flag. VK_PAUSE preserves the special Pause key
        // without accidentally toggling NumLock or synthesizing Control.
        return Ok(keyboard(0, VK_PAUSE, flags));
    }
    flags |= KEYEVENTF_SCANCODE;
    if scan.prefix == ScanPrefix::E0 {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    Ok(keyboard(u16::from(scan.code), 0, flags))
}

fn unicode_keys(ch: char, down: bool) -> Vec<INPUT> {
    let mut buffer = [0; 2];
    ch.encode_utf16(&mut buffer)
        .iter()
        .map(|unit| {
            keyboard(
                *unit,
                0,
                KEYEVENTF_UNICODE | if down { 0 } else { KEYEVENTF_KEYUP },
            )
        })
        .collect()
}

fn mouse(dx: i32, dy: i32, data: u32, flags: u32) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx,
                dy,
                mouseData: data,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: crate::capture::INJECTED_TAG as usize,
            },
        },
    }
}

#[derive(Default)]
pub(crate) struct Platform {
    wheel_pixels: WheelAccumulator,
    wheel_lines: WheelAccumulator,
    pub(crate) physical_cursor: bool,
}

impl Platform {
    pub(crate) fn new() -> Result<Self> {
        Ok(Self::default())
    }

    pub(crate) fn display_geometries() -> Result<Vec<DisplayGeometry>> {
        let mut displays = Vec::new();
        for index in 0.. {
            let mut device = DISPLAY_DEVICEW {
                cb: size_of::<DISPLAY_DEVICEW>() as u32,
                ..Default::default()
            };
            // SAFETY: The output buffer is initialized with its native size;
            // null enumerates adapters. No device-name pointer is retained.
            if unsafe { EnumDisplayDevicesW(ptr::null(), index, &mut device, 0) } == 0 {
                break;
            }
            if device.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP == 0 {
                continue;
            }
            let mut mode = DEVMODEW {
                dmSize: size_of::<DEVMODEW>() as u16,
                ..Default::default()
            };
            // SAFETY: DeviceName is a terminated array from EnumDisplayDevicesW,
            // and `mode` has the required initialized size.
            if unsafe {
                EnumDisplaySettingsW(device.DeviceName.as_ptr(), ENUM_CURRENT_SETTINGS, &mut mode)
            } == 0
            {
                return Err(os_error("query display settings"));
            }
            // SAFETY: A display DEVMODE initializes the display-position member.
            let position = unsafe { mode.Anonymous1.Anonymous2.dmPosition };
            let display = DisplayGeometry {
                id: u64::from(index),
                pixel_width: mode.dmPelsWidth,
                pixel_height: mode.dmPelsHeight,
                scale_factor: 1.0,
                origin_x: f64::from(position.x),
                origin_y: f64::from(position.y),
            };
            if device.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE != 0 {
                displays.insert(0, display);
            } else {
                displays.push(display);
            }
        }
        if displays.is_empty() {
            return Err(InputError::InvalidGeometry("no active displays"));
        }
        Ok(displays)
    }

    pub(crate) fn check(&self, input: HeldInput) -> Result<()> {
        if let HeldInput::Key(hid) = input {
            physical_key(hid, true)?;
        }
        Ok(())
    }

    pub(crate) fn emit(
        &mut self,
        input: HeldInput,
        down: bool,
        _repeated: bool,
        _held: &HeldInputs,
    ) -> Result<()> {
        match input {
            HeldInput::Key(hid) => send(&[physical_key(hid, down)?]),
            HeldInput::Char(ch) => send(&unicode_keys(ch, down)),
            HeldInput::Button(button) => {
                let (flags, data) = match (button, down) {
                    (MouseButton::Left, true) => (MOUSEEVENTF_LEFTDOWN, 0),
                    (MouseButton::Left, false) => (MOUSEEVENTF_LEFTUP, 0),
                    (MouseButton::Right, true) => (MOUSEEVENTF_RIGHTDOWN, 0),
                    (MouseButton::Right, false) => (MOUSEEVENTF_RIGHTUP, 0),
                    (MouseButton::Middle, true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
                    (MouseButton::Middle, false) => (MOUSEEVENTF_MIDDLEUP, 0),
                    (MouseButton::Back, true) => (MOUSEEVENTF_XDOWN, 1),
                    (MouseButton::Back, false) => (MOUSEEVENTF_XUP, 1),
                    (MouseButton::Forward, true) => (MOUSEEVENTF_XDOWN, 2),
                    (MouseButton::Forward, false) => (MOUSEEVENTF_XUP, 2),
                };
                send(&[mouse(0, 0, data, flags)])
            }
        }
    }

    pub(crate) fn mouse_move(
        &mut self,
        displays: &Displays,
        id: u64,
        x: f64,
        y: f64,
        _held: &HeldInputs,
    ) -> Result<()> {
        if self.physical_cursor {
            let (x, y) = displays.point(id, x, y, false)?;
            // SAFETY: coordinates are already in the input desktop's physical pixel space.
            if unsafe { SetPhysicalCursorPos(x.floor() as i32, y.floor() as i32) } == 0 {
                return Err(os_error("move physical cursor"));
            }
            return Ok(());
        }
        let (x, y) = displays.normalized(id, x, y)?;
        send(&[mouse(
            x,
            y,
            0,
            MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
        )])
    }

    pub(crate) fn mouse_move_relative(&mut self, dx: i32, dy: i32) -> Result<()> {
        send(&[mouse(
            dx,
            dy,
            0,
            MOUSEEVENTF_MOVE | MOUSEEVENTF_MOVE_NOCOALESCE,
        )])
    }

    pub(crate) fn mouse_wheel(
        &mut self,
        dx: f64,
        dy: f64,
        unit: ScrollUnit,
        _held: &HeldInputs,
    ) -> Result<()> {
        let (accumulator, x, y) = match unit {
            ScrollUnit::Line => {
                let notch = f64::from(WHEEL_DELTA);
                (&mut self.wheel_lines, dx * notch, dy * notch)
            }
            ScrollUnit::Pixel => {
                // One 120-tick notch scrolls the configured number of lines
                // or characters. Approximate 40 px per line and 8 px per
                // character because the receiving control's metrics are unknown.
                let x = dx * pixel_wheel_factor(SPI_GETWHEELSCROLLCHARS, 8.0, SM_CXSCREEN);
                let y = dy * pixel_wheel_factor(SPI_GETWHEELSCROLLLINES, 40.0, SM_CYSCREEN);
                (&mut self.wheel_pixels, x, y)
            }
        };
        let (x, y, rest_x, rest_y) = accumulator.preview(x, y)?;
        send_wheel(x, MOUSEEVENTF_HWHEEL)?;
        accumulator.x = rest_x;
        send_wheel(y, MOUSEEVENTF_WHEEL)?;
        accumulator.y = rest_y;
        Ok(())
    }
}

fn pixel_wheel_factor(setting: u32, unit_pixels: f64, screen_metric: i32) -> f64 {
    let mut units = 0u32;
    // SAFETY: Both selected SPI_GETWHEEL* actions write one UINT.
    if unsafe { SystemParametersInfoW(setting, 0, (&mut units as *mut u32).cast(), 0) } == 0 {
        units = 3;
    }
    let page = if units == u32::MAX {
        // SAFETY: This query takes only the system metric index.
        f64::from(unsafe { GetSystemMetrics(screen_metric) }).max(unit_pixels)
    } else {
        0.0
    };
    windows_pixel_wheel_factor(units, unit_pixels, page)
}

fn send_wheel(mut ticks: i32, flag: u32) -> Result<()> {
    while ticks != 0 {
        // WM_MOUSE(H)WHEEL carries a signed 16-bit delta.
        let chunk = ticks.clamp(i32::from(i16::MIN), i32::from(i16::MAX));
        send(&[mouse(0, 0, chunk as u32, flag)])?;
        ticks -= chunk;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extended_keys_and_pause_keep_their_native_identity() {
        let right_control = physical_key(HidUsage::keyboard(0xe4), false).expect("right control");
        // SAFETY: physical_key always constructs INPUT_KEYBOARD records.
        let key = unsafe { right_control.Anonymous.ki };
        assert_eq!(key.wScan, 0x1d);
        assert_eq!(key.wVk, 0);
        assert_eq!(
            key.dwFlags,
            KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY | KEYEVENTF_KEYUP
        );
        // SAFETY: physical_key always constructs INPUT_KEYBOARD records.
        let pause = unsafe {
            physical_key(HidUsage::keyboard(0x48), true)
                .expect("pause")
                .Anonymous
                .ki
        };
        assert_eq!(pause.wVk, VK_PAUSE);
        assert_eq!(pause.dwFlags, 0);
    }

    #[test]
    fn supplementary_unicode_uses_both_surrogates_on_both_edges() {
        for down in [true, false] {
            let events = unicode_keys('😀', down);
            assert_eq!(events.len(), 2);
            for (event, unit) in events.iter().zip([0xd83d, 0xde00]) {
                // SAFETY: unicode_keys always constructs INPUT_KEYBOARD records.
                let key = unsafe { event.Anonymous.ki };
                assert_eq!(key.wScan, unit);
                assert_eq!(key.wVk, 0);
                assert_eq!(
                    key.dwFlags,
                    KEYEVENTF_UNICODE | if down { 0 } else { KEYEVENTF_KEYUP }
                );
            }
        }
    }
}
