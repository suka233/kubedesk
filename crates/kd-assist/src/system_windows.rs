use super::{PowerAction, PrivacyGuard};
use crate::{Error, Result};
use std::{
    ptr::{null, null_mut},
    sync::mpsc,
    time::Duration,
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, ERROR_NOT_ALL_ASSIGNED, GetLastError},
    Graphics::Gdi::{BLACK_BRUSH, GetStockObject},
    Security::{
        AdjustTokenPrivileges, LUID_AND_ATTRIBUTES, LookupPrivilegeValueW, SE_PRIVILEGE_ENABLED,
        TOKEN_ADJUST_PRIVILEGES, TOKEN_PRIVILEGES, TOKEN_QUERY,
    },
    System::{
        LibraryLoader::GetModuleHandleW,
        Shutdown::*,
        StationsAndDesktops::{
            CloseDesktop, DESKTOP_CREATEWINDOW, DESKTOP_READOBJECTS, DESKTOP_WRITEOBJECTS,
            GetThreadDesktop, HDESK, OpenInputDesktop, SetThreadDesktop,
        },
        SystemInformation::OSVERSIONINFOW,
        Threading::{GetCurrentProcess, GetCurrentThreadId, OpenProcessToken},
    },
    UI::WindowsAndMessaging::*,
};

#[link(name = "ntdll")]
unsafe extern "system" {
    fn RtlGetVersion(version: *mut OSVERSIONINFOW) -> i32;
}

fn failed() -> Error {
    std::io::Error::last_os_error().into()
}
fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(Some(0)).collect()
}

struct Desktop {
    original: HDESK,
    opened: HDESK,
}
impl Desktop {
    fn attach() -> Result<Self> {
        // SAFETY: The guard stays on this fresh window thread; it is dropped only after all
        // windows are destroyed. The original desktop is borrowed, the opened one is owned.
        unsafe {
            let original = GetThreadDesktop(GetCurrentThreadId());
            let opened = OpenInputDesktop(
                0,
                0,
                DESKTOP_CREATEWINDOW | DESKTOP_READOBJECTS | DESKTOP_WRITEOBJECTS,
            );
            if opened.is_null() {
                return Err(failed());
            }
            if SetThreadDesktop(opened) == 0 {
                let error = failed();
                CloseDesktop(opened);
                return Err(error);
            }
            Ok(Self { original, opened })
        }
    }
}
impl Drop for Desktop {
    fn drop(&mut self) {
        // SAFETY: No windows remain on the opened desktop and both handles are valid.
        unsafe {
            SetThreadDesktop(self.original);
            CloseDesktop(self.opened);
        }
    }
}

pub(super) fn power(action: PowerAction) -> Result<()> {
    // SAFETY: Every native pointer is null or references a valid local buffer. Token handles
    // are restored and closed before return, including error paths.
    unsafe {
        let result = match action {
            PowerAction::Lock => LockWorkStation(),
            PowerAction::Logout => ExitWindowsEx(EWX_LOGOFF, SHTDN_REASON_FLAG_PLANNED),
            PowerAction::Restart => {
                let mut token = null_mut();
                if OpenProcessToken(
                    GetCurrentProcess(),
                    TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY,
                    &mut token,
                ) == 0
                {
                    return Err(failed());
                }
                let mut luid = std::mem::zeroed();
                if LookupPrivilegeValueW(null(), wide("SeShutdownPrivilege").as_ptr(), &mut luid)
                    == 0
                {
                    CloseHandle(token);
                    return Err(failed());
                }
                let privileges = TOKEN_PRIVILEGES {
                    PrivilegeCount: 1,
                    Privileges: [LUID_AND_ATTRIBUTES {
                        Luid: luid,
                        Attributes: SE_PRIVILEGE_ENABLED,
                    }],
                };
                let mut previous: TOKEN_PRIVILEGES = std::mem::zeroed();
                let mut size = 0;
                let enabled = AdjustTokenPrivileges(
                    token,
                    0,
                    &privileges,
                    std::mem::size_of_val(&previous) as u32,
                    &mut previous,
                    &mut size,
                );
                if enabled == 0 || GetLastError() == ERROR_NOT_ALL_ASSIGNED {
                    CloseHandle(token);
                    return Err(failed());
                }
                // A short grace period allows the encrypted acknowledgement to leave the host.
                let result = InitiateSystemShutdownExW(
                    null(),
                    null(),
                    5,
                    0,
                    1,
                    SHTDN_REASON_FLAG_PLANNED | SHTDN_REASON_MAJOR_APPLICATION,
                );
                AdjustTokenPrivileges(token, 0, &previous, 0, null_mut(), null_mut());
                CloseHandle(token);
                result
            }
        };
        if result != 0 { Ok(()) } else { Err(failed()) }
    }
}

struct Overlay {
    stop: mpsc::Sender<()>,
    thread: Option<std::thread::JoinHandle<()>>,
}
impl PrivacyGuard for Overlay {}
impl Drop for Overlay {
    fn drop(&mut self) {
        let _ = self.stop.send(());
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

pub(super) fn privacy(block_input: bool) -> Result<Box<dyn PrivacyGuard>> {
    let (stop, stopped) = mpsc::channel();
    let (ready, result) = mpsc::sync_channel(1);
    let thread = std::thread::Builder::new()
        .name("privacy-overlay".into())
        .spawn(move || {
            // SAFETY: All windows and input-block state belong to this thread. Every exit destroys
            // the window and unblocks input on the same thread that performed BlockInput.
            unsafe {
                let mut version: OSVERSIONINFOW = std::mem::zeroed();
                version.dwOSVersionInfoSize = std::mem::size_of_val(&version) as u32;
                if RtlGetVersion(&mut version) < 0 || version.dwBuildNumber < 19041 {
                    let _ = ready.send(Err(Error::Unsupported(
                        "capture exclusion needs Windows 10 build 19041 or later",
                    )));
                    return;
                }
                let _desktop = match Desktop::attach() {
                    Ok(desktop) => desktop,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                let class = wide("KubeDeskPrivacyOverlay");
                let module = GetModuleHandleW(null());
                let wc = WNDCLASSW {
                    lpfnWndProc: Some(DefWindowProcW),
                    hInstance: module,
                    lpszClassName: class.as_ptr(),
                    hbrBackground: GetStockObject(BLACK_BRUSH).cast(),
                    ..std::mem::zeroed()
                };
                RegisterClassW(&wc);
                let window = CreateWindowExW(
                    WS_EX_TOPMOST
                        | WS_EX_TOOLWINDOW
                        | WS_EX_NOACTIVATE
                        | WS_EX_LAYERED
                        | WS_EX_TRANSPARENT,
                    class.as_ptr(),
                    wide("Privacy mode").as_ptr(),
                    WS_POPUP,
                    GetSystemMetrics(SM_XVIRTUALSCREEN),
                    GetSystemMetrics(SM_YVIRTUALSCREEN),
                    GetSystemMetrics(SM_CXVIRTUALSCREEN),
                    GetSystemMetrics(SM_CYVIRTUALSCREEN),
                    null_mut(),
                    null_mut(),
                    module,
                    null(),
                );
                if window.is_null() {
                    let _ = ready.send(Err(failed()));
                    return;
                }
                // A layered window needs its attributes before DWM accepts a capture
                // affinity for it; set them and show the window first.
                SetLayeredWindowAttributes(window, 0, 255, LWA_ALPHA);
                ShowWindow(window, SW_SHOWNOACTIVATE);
                if SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE) == 0 {
                    let error = failed();
                    DestroyWindow(window);
                    let _ = ready.send(Err(error));
                    return;
                }
                let _input = if block_input {
                    match kd_input::block_local_input() {
                        Ok(input) => Some(input),
                        Err(error) => {
                            DestroyWindow(window);
                            let _ = ready.send(Err(Error::Platform(error.to_string())));
                            return;
                        }
                    }
                } else {
                    None
                };
                if ready.send(Ok(())).is_ok() {
                    loop {
                        match stopped.recv_timeout(Duration::from_millis(16)) {
                            Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
                            Err(mpsc::RecvTimeoutError::Timeout) => {}
                        }
                        SetWindowPos(
                            window,
                            HWND_TOPMOST,
                            GetSystemMetrics(SM_XVIRTUALSCREEN),
                            GetSystemMetrics(SM_YVIRTUALSCREEN),
                            GetSystemMetrics(SM_CXVIRTUALSCREEN),
                            GetSystemMetrics(SM_CYVIRTUALSCREEN),
                            SWP_NOACTIVATE,
                        );
                        let mut message = std::mem::zeroed();
                        while PeekMessageW(&mut message, null_mut(), 0, 0, PM_REMOVE) != 0 {
                            TranslateMessage(&message);
                            DispatchMessageW(&message);
                        }
                    }
                }
                DestroyWindow(window);
            }
        })?;
    result
        .recv_timeout(Duration::from_secs(5))
        .map_err(|_| Error::Platform("privacy setup timed out".into()))??;
    Ok(Box::new(Overlay {
        stop,
        thread: Some(thread),
    }))
}
