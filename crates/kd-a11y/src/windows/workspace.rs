use super::*;
use crate::workspace::{
    InstalledApp, Placement, Process, RunningApp, Window, WindowMode, ZoomApp, application_key,
    application_paths,
};
use ::windows::{
    Win32::{
        Foundation::{
            ERROR_INSUFFICIENT_BUFFER, ERROR_INVALID_PARAMETER, FILETIME, HANDLE, LPARAM,
            RPC_E_CHANGED_MODE, WPARAM,
        },
        Graphics::{Dwm::DwmFlush, Gdi::*},
        System::{
            Com::{COINIT_APARTMENTTHREADED, CoTaskMemFree, IPersistFile, STGM_READ},
            Diagnostics::ToolHelp::*,
            Environment::ExpandEnvironmentStringsW,
            Threading::GetProcessTimes,
        },
        UI::{Input::KeyboardAndMouse::*, Shell::*},
    },
    core::{GUID, PCWSTR, w},
};
use std::{
    collections::{BTreeMap, HashSet},
    ffi::OsString,
    os::windows::ffi::{OsStrExt, OsStringExt},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime},
};

struct OwnedHandle(HANDLE);
impl Drop for OwnedHandle {
    fn drop(&mut self) {
        // SAFETY: These handles were acquired by the owning guards.
        let _ = unsafe { CloseHandle(self.0) };
    }
}

fn open_process(pid: u32) -> Result<OwnedHandle> {
    // SAFETY: Query-only access; the return value is owned on success.
    unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }
        .map(OwnedHandle)
        .map_err(|error| {
            if error.code() == ::windows::core::HRESULT::from_win32(ERROR_INVALID_PARAMETER.0) {
                Error::WindowNotFound
            } else {
                native_error(error)
            }
        })
}

fn identity(pid: u32, handle: &OwnedHandle) -> Result<Process> {
    let (mut creation, mut exit, mut kernel, mut user) = (
        FILETIME::default(),
        FILETIME::default(),
        FILETIME::default(),
        FILETIME::default(),
    );
    // SAFETY: All outputs are writable and the process handle stays live.
    unsafe { GetProcessTimes(handle.0, &mut creation, &mut exit, &mut kernel, &mut user) }
        .map_err(native_error)?;
    Ok(Process {
        pid,
        started: (u64::from(creation.dwHighDateTime) << 32) | u64::from(creation.dwLowDateTime),
    })
}

/// Resolves a process's creation timestamp to distinguish reused PIDs.
pub fn process(pid: u32) -> Result<Process> {
    identity(pid, &open_process(pid)?)
}

fn live(window: Window) -> Result<HWND> {
    let hwnd = HWND(window.id.0 as usize as *mut _);
    let mut pid = 0;
    // SAFETY: HWND is validated by the window manager; PID storage is writable.
    if unsafe { GetWindowThreadProcessId(hwnd, Some(&mut pid)) } == 0
        || pid != window.owner.pid
        || process(pid)? != window.owner
    {
        return Err(Error::WindowNotFound);
    }
    Ok(hwnd)
}

fn logical(rect: RECT) -> LogicalRect {
    LogicalRect {
        x: f64::from(rect.left),
        y: f64::from(rect.top),
        width: f64::from(rect.right.saturating_sub(rect.left)),
        height: f64::from(rect.bottom.saturating_sub(rect.top)),
    }
}

fn native_rect(rect: LogicalRect) -> RECT {
    RECT {
        left: rect.x.round() as i32,
        top: rect.y.round() as i32,
        right: (rect.x + rect.width).round() as i32,
        bottom: (rect.y + rect.height).round() as i32,
    }
}

fn visible_rect(hwnd: HWND) -> Result<RECT> {
    let mut rect = RECT::default();
    // SAFETY: The caller resolved HWND; the rectangle is the type expected by DWM.
    unsafe {
        if DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            (&mut rect as *mut RECT).cast(),
            size_of::<RECT>() as u32,
        )
        .is_err()
        {
            GetWindowRect(hwnd, &mut rect).map_err(native_error)?;
        }
    }
    Ok(rect)
}

/// Reads the visible window frame in desktop pixels.
pub fn rect(window: Window) -> Result<LogicalRect> {
    let _dpi = DpiGuard::enter()?;
    Ok(logical(visible_rect(live(window)?)?))
}

/// Gets the OS-selected monitor's work area in desktop pixels.
pub fn work_area(window: Window) -> Result<LogicalRect> {
    let _dpi = DpiGuard::enter()?;
    let hwnd = live(window)?;
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    // SAFETY: MonitorFromWindow returns a monitor handle when the desktop has displays.
    if unsafe { GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mut info) }
        .as_bool()
    {
        Ok(logical(info.rcWork))
    } else {
        Err(native_error(::windows::core::Error::from_thread()))
    }
}

/// Restores minimized windows and asks Windows to give the target foreground focus.
pub fn activate(window: Window, allow_input: bool) -> Result<()> {
    let hwnd = live(window)?;
    // SAFETY: The window belongs to the resolved target. Foreground policy is enforced by Windows.
    unsafe {
        if IsIconic(hwnd).as_bool() {
            if !ShowWindowAsync(hwnd, SW_RESTORE).as_bool() {
                return Err(native_error(::windows::core::Error::from_thread()));
            }
            for _ in 0..10 {
                if !IsIconic(hwnd).as_bool() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(35));
            }
            if IsIconic(hwnd).as_bool() {
                return Err(Error::Platform("window remained minimized".into()));
            }
        }
        if GetForegroundWindow() == hwnd {
            return Ok(());
        }
        let requested = SetForegroundWindow(hwnd).as_bool();
        if requested && wait_for_foreground(hwnd) {
            return Ok(());
        }
        if allow_input
            && request_foreground_unlock()
            && SetForegroundWindow(hwnd).as_bool()
            && wait_for_foreground(hwnd)
        {
            return Ok(());
        }
    }
    Err(Error::Platform(
        "Windows denied foreground activation".into(),
    ))
}

fn wait_for_foreground(hwnd: HWND) -> bool {
    // Cross-thread activation may be delivered asynchronously to the window.
    let deadline = std::time::Instant::now() + Duration::from_millis(250);
    loop {
        // SAFETY: This is a read-only query of the global foreground window.
        if unsafe { GetForegroundWindow() } == hwnd {
            return true;
        }
        if std::time::Instant::now() >= deadline {
            return false;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn request_foreground_unlock() -> bool {
    // Windows documents ALT as a way to re-enable SetForegroundWindow. Only
    // use this on an input-authorized session and avoid changing held modifiers.
    let modifiers = [VK_MENU, VK_CONTROL, VK_SHIFT, VK_LWIN, VK_RWIN];
    // SAFETY: These are valid virtual-key codes and the call only reads key state.
    if modifiers
        .into_iter()
        .any(|key| unsafe { GetAsyncKeyState(i32::from(key.0)) } < 0)
    {
        return false;
    }
    let events = [
        keyboard_event(VK_MENU, false),
        keyboard_event(VK_MENU, true),
    ];
    // SAFETY: The input array matches the documented layout and contains a balanced key pair.
    let sent = unsafe { SendInput(&events, size_of::<INPUT>() as i32) };
    if sent == 1 {
        // SAFETY: Retry releasing the key if only the press was accepted.
        let _ = unsafe { SendInput(&events[1..], size_of::<INPUT>() as i32) };
    }
    sent as usize == events.len()
}

fn keyboard_event(key: VIRTUAL_KEY, up: bool) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: key,
                dwFlags: if up {
                    KEYEVENTF_KEYUP
                } else {
                    KEYBD_EVENT_FLAGS::default()
                },
                ..Default::default()
            },
        },
    }
}

fn window_placement(hwnd: HWND) -> Result<WINDOWPLACEMENT> {
    let mut placement = WINDOWPLACEMENT {
        length: size_of::<WINDOWPLACEMENT>() as u32,
        ..Default::default()
    };
    // SAFETY: Placement is initialized with the required struct size.
    unsafe { GetWindowPlacement(hwnd, &mut placement) }.map_err(native_error)?;
    Ok(placement)
}

/// Saves the visible and normal frame plus the window's maximized state.
pub fn placement(window: Window) -> Result<Placement> {
    let _dpi = DpiGuard::enter()?;
    let hwnd = live(window)?;
    let placement = window_placement(hwnd)?;
    let mode = if placement.showCmd == SW_SHOWMAXIMIZED.0 as u32 {
        WindowMode::Maximized
    } else {
        WindowMode::Normal
    };
    Ok(Placement {
        bounds: logical(visible_rect(hwnd)?),
        normal_bounds: Some(logical(placement.rcNormalPosition)),
        mode,
    })
}

/// Restores a maximized window and reads its visible normal frame.
pub fn exit_special(window: Window) -> Result<LogicalRect> {
    let _dpi = DpiGuard::enter()?;
    let hwnd = live(window)?;
    // SAFETY: The window has been resolved against its original process.
    unsafe {
        if IsZoomed(hwnd).as_bool() {
            if !ShowWindowAsync(hwnd, SW_RESTORE).as_bool() {
                return Err(native_error(::windows::core::Error::from_thread()));
            }
            for _ in 0..10 {
                if !IsZoomed(hwnd).as_bool() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(35));
            }
            if IsZoomed(hwnd).as_bool() {
                return Err(Error::Platform("window remained maximized".into()));
            }
        }
    }
    Ok(logical(visible_rect(hwnd)?))
}

/// Adjusts the visible frame while accounting for the invisible resize border.
pub fn resize(window: Window, rect: LogicalRect) -> Result<LogicalRect> {
    let _dpi = DpiGuard::enter()?;
    let hwnd = live(window)?;
    let visible = visible_rect(hwnd)?;
    let mut outer = RECT::default();
    let desired = native_rect(rect);
    // SAFETY: Window identity and the physical DPI context have been established.
    unsafe {
        GetWindowRect(hwnd, &mut outer).map_err(native_error)?;
        let left = desired.left + (outer.left - visible.left);
        let top = desired.top + (outer.top - visible.top);
        let right = desired.right + (outer.right - visible.right);
        let bottom = desired.bottom + (outer.bottom - visible.bottom);
        SetWindowPos(
            hwnd,
            None,
            left,
            top,
            right - left,
            bottom - top,
            SWP_NOACTIVATE | SWP_NOZORDER,
        )
        .map_err(native_error)?;
        let _ = DwmFlush();
    }
    Ok(logical(visible_rect(hwnd)?))
}

/// Restores the original normal or maximized Win32 window placement.
pub fn restore(window: Window, saved: Placement) -> Result<()> {
    let _dpi = DpiGuard::enter()?;
    let hwnd = live(window)?;
    let mut placement = window_placement(hwnd)?;
    let expected = if saved.mode == WindowMode::Maximized {
        SW_SHOWMAXIMIZED
    } else {
        SW_SHOWNORMAL
    }
    .0 as u32;
    let normal = native_rect(saved.normal_bounds.unwrap_or(saved.bounds));
    if placement.rcNormalPosition == normal && placement.showCmd == expected {
        return Ok(());
    }
    placement.rcNormalPosition = normal;
    placement.showCmd = expected;
    // SAFETY: This is a placement read from the same window with its normal frame updated.
    unsafe { SetWindowPlacement(hwnd, &placement) }.map_err(native_error)?;
    let actual = window_placement(hwnd)?;
    if actual.showCmd != expected || actual.rcNormalPosition != normal {
        return Err(Error::Platform(
            "Windows did not restore the original placement".into(),
        ));
    }
    Ok(())
}

/// Requests the same normal close as a title-bar close button.
pub fn close(window: Window) -> Result<()> {
    let hwnd = live(window)?;
    // SAFETY: WM_CLOSE has no pointer payload. Windows enforces integrity boundaries.
    unsafe { PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0)) }.map_err(native_error)
}

/// Requests normal closure of the application's top-level windows.
pub fn quit(owner: Process, windows: &[Window]) -> Result<()> {
    if process(owner.pid)? != owner {
        return Err(Error::WindowNotFound);
    }
    let mut sent = false;
    for window in windows
        .iter()
        .copied()
        .filter(|window| window.owner == owner)
    {
        match close(window) {
            Ok(()) => sent = true,
            Err(Error::WindowNotFound) => (),
            Err(error) => return Err(error),
        }
    }
    if sent {
        Ok(())
    } else {
        Err(Error::Unsupported("application has no closeable windows"))
    }
}

/// Sends Ctrl+N to a window only after Windows grants foreground focus.
pub fn new_window(owner: Process, window: Option<Window>) -> Result<()> {
    let window = window.ok_or(Error::Unsupported(
        "application has no foreground-able window",
    ))?;
    let before: HashSet<_> = list_windows()?
        .into_iter()
        .filter(|item| item.pid == owner.pid)
        .map(|item| item.id)
        .collect();
    activate(window, true)?;
    send_ctrl_shortcut(live(window)?, VK_N)?;
    for _ in 0..12 {
        std::thread::sleep(Duration::from_millis(60));
        if list_windows()?
            .into_iter()
            .any(|item| item.pid == owner.pid && !before.contains(&item.id))
        {
            return Ok(());
        }
    }
    Err(Error::Unsupported("new window was not observed"))
}

/// Sends one app zoom shortcut only while the resolved HWND is foreground.
pub fn zoom_step(window: Window, app: ZoomApp, increase: bool) -> Result<()> {
    let key = match (app, increase) {
        (ZoomApp::WindowsTerminal, true) => VK_ADD,
        (ZoomApp::WindowsTerminal, false) => VK_SUBTRACT,
        (ZoomApp::WindowsVsCode, true) => VK_OEM_PLUS,
        (ZoomApp::WindowsVsCode, false) => VK_OEM_MINUS,
        _ => return Err(Error::Unsupported("application zoom")),
    };
    send_ctrl_shortcut(live(window)?, key)
}

fn send_ctrl_shortcut(hwnd: HWND, key: VIRTUAL_KEY) -> Result<()> {
    let events = [
        keyboard_event(VK_CONTROL, false),
        keyboard_event(key, false),
        keyboard_event(key, true),
        keyboard_event(VK_CONTROL, true),
    ];
    // SAFETY: The input array matches the documented layout. No keys are sent if focus was lost.
    unsafe {
        if GetForegroundWindow() != hwnd {
            return Err(Error::Platform("application lost foreground focus".into()));
        }
        if [VK_MENU, VK_CONTROL, VK_SHIFT, VK_LWIN, VK_RWIN]
            .into_iter()
            .any(|key| GetAsyncKeyState(i32::from(key.0)) < 0)
        {
            return Err(Error::Platform(
                "a keyboard modifier is already held".into(),
            ));
        }
        let sent = SendInput(&events, size_of::<INPUT>() as i32) as usize;
        if sent != events.len() {
            if sent == 1 {
                let _ = SendInput(&events[3..], size_of::<INPUT>() as i32);
            } else if sent == 2 {
                let _ = SendInput(&events[2..], size_of::<INPUT>() as i32);
                // The shortcut key went down, so count this step.
                return Ok(());
            } else if sent == 3 {
                let _ = SendInput(&events[3..], size_of::<INPUT>() as i32);
                return Ok(());
            }
            return Err(Error::PermissionDenied("Windows input or integrity level"));
        }
    }
    Ok(())
}

fn executable_identifier(path: &Path) -> Option<String> {
    Some(path.file_name()?.to_str()?.to_lowercase())
}

fn wide(path: &Path) -> Vec<u16> {
    path.as_os_str().encode_wide().chain([0]).collect()
}

fn from_wide(value: &[u16]) -> PathBuf {
    PathBuf::from(OsString::from_wide(
        &value[..value.iter().position(|ch| *ch == 0).unwrap_or(value.len())],
    ))
}

fn path_for_process(owned: &OwnedHandle) -> Option<PathBuf> {
    let query = |value: &mut [u16]| {
        let mut length = value.len() as u32;
        // SAFETY: The handle grants query access and the path buffer is writable.
        unsafe {
            QueryFullProcessImageNameW(
                owned.0,
                PROCESS_NAME_WIN32,
                PWSTR(value.as_mut_ptr()),
                &mut length,
            )
        }?;
        Ok::<_, ::windows::core::Error>(from_wide(&value[..length as usize]))
    };
    match query(&mut [0; 260]) {
        Ok(path) => Some(path),
        Err(error)
            if error.code()
                == ::windows::core::HRESULT::from_win32(ERROR_INSUFFICIENT_BUFFER.0) =>
        {
            query(&mut vec![0; 32_768]).ok()
        }
        Err(_) => None,
    }
}

/// Enumerates processes with user-facing top-level windows or matching Start Menu entries.
pub fn running_apps(windows: &[WindowInfo], installed: &[InstalledApp]) -> Vec<RunningApp> {
    let window_pids: HashSet<_> = windows
        .iter()
        .filter(|window| window.pid != 0 && !window.title.is_empty())
        .map(|window| window.pid)
        .collect();
    let known: HashSet<_> = installed
        .iter()
        .filter_map(|app| app.executable.as_ref())
        .map(|path| application_key(path))
        .collect();
    let mut pids = window_pids.clone();
    // SAFETY: The process snapshot is read-only and has a scoped handle.
    unsafe {
        if let Ok(snapshot) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) {
            let snapshot = OwnedHandle(snapshot);
            let mut entry = PROCESSENTRY32W {
                dwSize: size_of::<PROCESSENTRY32W>() as u32,
                ..Default::default()
            };
            let mut next = Process32FirstW(snapshot.0, &mut entry);
            while next.is_ok() {
                if entry.th32ProcessID != 0 {
                    pids.insert(entry.th32ProcessID);
                }
                next = Process32NextW(snapshot.0, &mut entry);
            }
        }
    }
    pids.into_iter()
        .filter(|pid| *pid != std::process::id())
        .filter_map(|pid| {
            let owned = open_process(pid).ok()?;
            let path = path_for_process(&owned)?;
            if !window_pids.contains(&pid) && !known.contains(&application_key(&path)) {
                return None;
            }
            let name = path.file_stem()?.to_string_lossy().into_owned();
            Some(RunningApp {
                identifier: executable_identifier(&path),
                path,
                name,
                process: identity(pid, &owned).ok()?,
            })
        })
        .collect()
}

fn known_folder(id: &GUID) -> Option<PathBuf> {
    // SAFETY: Windows allocates a null-terminated path on success.
    let raw = unsafe { SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, None) }.ok()?;
    // SAFETY: Read the owned string before releasing it with the paired allocator.
    let path = unsafe { from_wide(raw.as_wide()) };
    unsafe { CoTaskMemFree(Some(raw.0.cast())) };
    Some(path)
}

fn shell_apartment() -> Result<Option<ComGuard>> {
    // SAFETY: A successful initialization is balanced on this thread.
    let status = unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) };
    if status.is_ok() {
        Ok(Some(ComGuard))
    } else if status == RPC_E_CHANGED_MODE {
        // The embedding application's existing apartment stays initialized.
        Ok(None)
    } else {
        Err(native_error(::windows::core::Error::from_hresult(status)))
    }
}

fn link_executable(path: &Path) -> Option<PathBuf> {
    let path = wide(path);
    let mut target = vec![0; 32_768];
    // SAFETY: The calling thread initialized COM. Read the existing link
    // without resolving it or executing any parameters.
    unsafe {
        let link: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER).ok()?;
        link.cast::<IPersistFile>()
            .ok()?
            .Load(PCWSTR(path.as_ptr()), STGM_READ)
            .ok()?;
        // A shortcut with arguments, such as a developer prompt that runs
        // cmd.exe, is a different app from a plain process of that program.
        let mut arguments = vec![0; 1024];
        if link.GetArguments(&mut arguments).is_err()
            || arguments
                .iter()
                .take_while(|&&unit| unit != 0)
                .any(|&unit| unit != b' ' as u16)
        {
            return None;
        }
        // Prefer the regular path, which is usually already expanded.
        let resolved = link.GetPath(&mut target, std::ptr::null_mut(), 0).is_ok();
        if !resolved || target.first() == Some(&0) {
            target.fill(0);
            link.GetPath(&mut target, std::ptr::null_mut(), SLGP_RAWPATH.0 as u32)
                .ok()?;
        }
        if target
            .iter()
            .take_while(|&&unit| unit != 0)
            .any(|&unit| unit == b'%' as u16)
        {
            let mut expanded = vec![0; target.len()];
            let length = ExpandEnvironmentStringsW(PCWSTR(target.as_ptr()), Some(&mut expanded));
            if length == 0 || length as usize > expanded.len() {
                return None;
            }
            target = expanded;
        }
    }
    let path = from_wide(&target);
    (path.is_absolute()
        && path
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("exe")))
    .then_some(path)
}

type FileStamp = (SystemTime, u64);

fn stamp(path: &Path) -> Option<FileStamp> {
    let metadata = std::fs::metadata(path).ok()?;
    Some((metadata.modified().ok()?, metadata.len()))
}

struct StartMenu {
    roots: Vec<PathBuf>,
    directories: Vec<(PathBuf, Option<FileStamp>)>,
    shortcuts: BTreeMap<PathBuf, (Option<FileStamp>, InstalledApp)>,
}

/// Enumerates Start Menu shortcuts from the current user and common program menus.
pub fn installed_apps() -> Vec<InstalledApp> {
    static CACHE: Mutex<Option<Arc<StartMenu>>> = Mutex::new(None);
    let previous = CACHE.lock().expect("Start Menu cache").clone();
    let roots: Vec<_> = [FOLDERID_StartMenu, FOLDERID_CommonStartMenu]
        .iter()
        .filter_map(known_folder)
        .collect();
    let mut directories = Vec::new();
    let paths = if let Some(previous) = &previous
        && previous.roots == roots
        && previous
            .directories
            .iter()
            .all(|(dir, modified)| stamp(dir) == *modified)
    {
        directories = previous.directories.clone();
        previous.shortcuts.keys().cloned().collect()
    } else {
        application_paths(&roots, "lnk", |dir| {
            directories.push((dir.to_owned(), stamp(dir)))
        })
    };
    let mut apartment = None;
    let mut shortcuts = BTreeMap::new();
    for path in paths {
        let Some(name) = path
            .file_stem()
            .map(|name| name.to_string_lossy().into_owned())
        else {
            continue;
        };
        let modified = stamp(&path);
        let (stamp, entry) = match previous.as_ref().and_then(|menu| menu.shortcuts.get(&path)) {
            Some((old_stamp, entry)) if modified.is_some() && modified == *old_stamp => {
                (modified, entry.clone())
            }
            _ => {
                let com = apartment.get_or_insert_with(shell_apartment);
                let executable = com.is_ok().then(|| link_executable(&path)).flatten();
                let stamp = com.is_ok().then_some(modified).flatten();
                (
                    stamp,
                    InstalledApp {
                        path: path.clone(),
                        name,
                        identifier: executable.as_deref().and_then(executable_identifier),
                        executable,
                    },
                )
            }
        };
        shortcuts.insert(path, (stamp, entry));
    }
    let apps = shortcuts.values().map(|(_, app)| app.clone()).collect();
    *CACHE.lock().expect("Start Menu cache") = Some(Arc::new(StartMenu {
        roots,
        directories,
        shortcuts,
    }));
    apps
}

/// Opens a host-discovered program or shortcut without accepting caller arguments.
pub fn launch(path: &Path) -> Result<()> {
    let _apartment = shell_apartment()?;
    let path = wide(path);
    // SAFETY: The program is a retained local catalog path.
    let result = unsafe {
        ShellExecuteW(
            None,
            w!("open"),
            PCWSTR(path.as_ptr()),
            PCWSTR::null(),
            PCWSTR::null(),
            SW_SHOWNORMAL,
        )
    };
    if result.0 as isize > 32 {
        Ok(())
    } else {
        Err(Error::Platform(format!(
            "application launch failed ({})",
            result.0 as isize
        )))
    }
}

/// Asks the login user's desktop shell to open the app outside the helper job.
pub fn launch_in_user_shell(path: &Path) -> Result<()> {
    use ::windows::{
        Win32::System::{
            Com::{CLSCTX_LOCAL_SERVER, CoCreateInstance, IServiceProvider},
            Variant::VARIANT,
        },
        core::{BSTR, Interface},
    };
    let _apartment = shell_apartment()?;
    // SAFETY: All COM calls are on this initialized apartment. The desktop
    // automation object belongs to the current interactive user's Explorer.
    let result = unsafe {
        (|| -> ::windows::core::Result<()> {
            let windows: IShellWindows =
                CoCreateInstance(&ShellWindows, None, CLSCTX_LOCAL_SERVER)?;
            let desktop = windows.FindWindowSW(
                &VARIANT::from(0i32),
                std::ptr::null(),
                SWC_DESKTOP,
                &mut 0,
                SWFO_NEEDDISPATCH,
            )?;
            let service: IServiceProvider = desktop.cast()?;
            let browser: IShellBrowser = service.QueryService(&SID_STopLevelBrowser)?;
            let view = browser.QueryActiveShellView()?;
            let folder: IShellFolderViewDual = view.GetItemObject(SVGIO_BACKGROUND)?;
            let explorer: IShellDispatch2 = folder.Application()?.cast()?;
            let path = BSTR::from_wide(&path.as_os_str().encode_wide().collect::<Vec<_>>());
            explorer.ShellExecute(
                &path,
                &VARIANT::default(),
                &VARIANT::default(),
                &VARIANT::default(),
                &VARIANT::from(SW_SHOWNORMAL.0),
            )
        })()
    };
    result.map_err(native_error)
}

/// Retrieves the shell's small application icon as a 32×32 RGBA bitmap.
pub fn icon(path: &Path) -> Option<Vec<u8>> {
    let _apartment = shell_apartment().ok()?;
    let path = wide(path);
    let mut info = SHFILEINFOW::default();
    // SAFETY: Shell fills the output struct and transfers ownership of hIcon.
    unsafe {
        if SHGetFileInfoW(
            PCWSTR(path.as_ptr()),
            Default::default(),
            Some(&mut info),
            size_of::<SHFILEINFOW>() as u32,
            SHGFI_ICON | SHGFI_SMALLICON,
        ) == 0
        {
            return None;
        }
        let pixels = icon_pixels(info.hIcon);
        let _ = DestroyIcon(info.hIcon);
        pixels
    }
}

unsafe fn icon_pixels(icon: HICON) -> Option<Vec<u8>> {
    const SIZE: i32 = 32;
    let bitmap = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: SIZE,
            biHeight: -SIZE,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut bits = std::ptr::null_mut();
    // SAFETY: The DC and DIB are local to this call and destroyed after copying pixels.
    unsafe {
        let dib = CreateDIBSection(None, &bitmap, DIB_RGB_COLORS, &mut bits, None, 0).ok()?;
        let dc = CreateCompatibleDC(None);
        let pixels = if !dc.is_invalid() && !bits.is_null() {
            let data = std::slice::from_raw_parts_mut(
                bits.cast::<u8>(),
                SIZE as usize * SIZE as usize * 4,
            );
            data.fill(0);
            let previous = SelectObject(dc, HGDIOBJ(dib.0));
            let drawn = DrawIconEx(dc, 0, 0, icon, SIZE, SIZE, 0, None, DI_NORMAL).is_ok();
            let _ = GdiFlush();
            let _ = SelectObject(dc, previous);
            drawn.then(|| {
                let mut data = data.to_vec();
                let has_alpha = data.chunks_exact(4).any(|pixel| pixel[3] != 0);
                for pixel in data.chunks_exact_mut(4) {
                    pixel.swap(0, 2);
                    if !has_alpha && pixel[..3] != [0, 0, 0] {
                        pixel[3] = 255;
                    }
                }
                data
            })
        } else {
            None
        };
        let _ = DeleteDC(dc);
        let _ = DeleteObject(HGDIOBJ(dib.0));
        pixels
    }
}
