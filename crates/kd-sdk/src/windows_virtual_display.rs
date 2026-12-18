//! Launch and inspect the installed Windows virtual display package.

use std::{
    ffi::OsString,
    io,
    os::windows::{
        ffi::{OsStrExt, OsStringExt},
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
        process::CommandExt,
    },
    path::{Path, PathBuf},
    process::Command,
    ptr::null_mut,
};

use windows_sys::{
    Win32::{
        Foundation::WAIT_OBJECT_0,
        System::{
            Com::{
                COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE, CoInitializeEx, CoUninitialize,
            },
            SystemInformation::GetSystemDirectoryW,
            Threading::{CREATE_NO_WINDOW, GetExitCodeProcess, INFINITE, WaitForSingleObject},
        },
        UI::{
            Shell::{
                IsUserAnAdmin, SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC, SEE_MASK_NOCLOSEPROCESS,
                SHELLEXECUTEINFOW, ShellExecuteExW,
            },
            WindowsAndMessaging::SW_HIDE,
        },
    },
    w,
};

/// Installer or script exit code when the driver package is unavailable.
pub const UNAVAILABLE: u32 = 10;
/// Installer or script exit code when administrator privileges are required.
pub const NOT_ADMIN: u32 = 11;
/// Installer or script exit code when another driver operation owns the lock.
pub const BUSY: u32 = 12;
/// Installer script exit code when Windows refuses to trust the local signing certificate.
pub const CERTIFICATE_DENIED: u32 = 20;

/// Which installed executable is requesting access to its driver package.
#[derive(Clone, Copy)]
pub enum EntryPoint {
    /// An installed desktop app.
    Desktop,
    /// The installed command-line executable.
    Cli,
}

/// An operation the installed command-line executable can perform.
#[derive(Clone, Copy)]
pub enum Action {
    /// Sign and install the driver package.
    Install,
    /// Remove the driver and its local trust.
    Remove,
}

/// Files in an installation registered for the current product.
pub struct Installation {
    directory: PathBuf,
}

impl Installation {
    /// Finds the driver package belonging to the running, installed executable.
    pub fn current(entry: EntryPoint) -> Option<Self> {
        use crate::updates::{registered_directory, registered_executable, registration_complete};

        let directory = registered_directory().ok()??;
        let cli = directory.join("kubedesk.exe");
        let executable = match entry {
            EntryPoint::Desktop => registered_executable().ok()?,
            EntryPoint::Cli => cli.clone(),
        };
        let current = std::env::current_exe().ok()?.canonicalize().ok()?;
        let registered = executable.canonicalize().ok()?;
        if !current
            .as_os_str()
            .eq_ignore_ascii_case(registered.as_os_str())
            || !registration_complete()
            || !directory.join("uninstall.exe").is_file()
            || !cli.is_file()
            || !directory.join("virtual-display-driver.ps1").is_file()
            || !["inf", "cat", "dll"].iter().all(|extension| {
                directory
                    .join(format!(
                        "virtual-display/KubeDeskVirtualDisplay.{extension}"
                    ))
                    .is_file()
            })
        {
            return None;
        }
        Some(Self { directory })
    }

    /// Path to the installer transcript.
    pub fn log(&self) -> PathBuf {
        self.directory.join("virtual-display-install.log")
    }

    /// Runs the bundled Windows PowerShell script from an elevated CLI.
    pub fn run_script(&self, action: Action) -> io::Result<u32> {
        // SAFETY: Checks membership in the active token's administrators group.
        if unsafe { IsUserAnAdmin() } == 0 {
            return Ok(NOT_ADMIN);
        }
        let system = system_directory()?;
        let status = Command::new(system.join("WindowsPowerShell/v1.0/powershell.exe"))
            .args([
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(self.directory.join("virtual-display-driver.ps1"))
            .arg("-Action")
            .arg(match action {
                Action::Install => "Install",
                Action::Remove => "Uninstall",
            })
            .arg("-LogPath")
            .arg(self.log())
            .current_dir(&system)
            .creation_flags(CREATE_NO_WINDOW)
            .status()?;
        status
            .code()
            .map(|code| code as u32)
            .ok_or_else(|| io::Error::other("Windows PowerShell did not return an exit code"))
    }

    /// Requests elevation for the installed CLI and waits for its exit code.
    pub fn run_elevated(&self, action: Action) -> io::Result<u32> {
        let cli = wide(&self.directory.join("kubedesk.exe"));
        let system = wide(&system_directory()?);
        let mut execute = SHELLEXECUTEINFOW {
            cbSize: size_of::<SHELLEXECUTEINFOW>() as u32,
            fMask: SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI,
            lpVerb: w!("runas"),
            lpFile: cli.as_ptr(),
            lpParameters: match action {
                Action::Install => w!("virtual-display setup"),
                Action::Remove => w!("virtual-display remove"),
            },
            lpDirectory: system.as_ptr(),
            nShow: SW_HIDE,
            ..Default::default()
        };
        // SAFETY: The input strings and structure remain live through the shell call.
        let com = unsafe {
            CoInitializeEx(
                null_mut(),
                (COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) as u32,
            )
        };
        let launched = unsafe { ShellExecuteExW(&mut execute) };
        let error = (launched == 0).then(io::Error::last_os_error);
        if com >= 0 {
            // SAFETY: Balances a successful initialization on the current thread.
            unsafe { CoUninitialize() };
        }
        if let Some(error) = error {
            return Err(error);
        }
        if execute.hProcess.is_null() {
            return Err(io::Error::other("the elevated CLI did not start"));
        }
        // SAFETY: SEE_MASK_NOCLOSEPROCESS transfers ownership of the returned process handle.
        let process = unsafe { OwnedHandle::from_raw_handle(execute.hProcess) };
        let mut code = 0;
        // SAFETY: The process handle is owned and the exit code buffer is writable.
        unsafe {
            if WaitForSingleObject(process.as_raw_handle(), INFINITE) != WAIT_OBJECT_0
                || GetExitCodeProcess(process.as_raw_handle(), &mut code) == 0
            {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(code)
    }
}

fn wide(path: &Path) -> Vec<u16> {
    path.as_os_str().encode_wide().chain([0]).collect()
}

fn system_directory() -> io::Result<PathBuf> {
    let mut path = [0; 260];
    // SAFETY: The buffer is writable for the capacity passed to Windows.
    let len = unsafe { GetSystemDirectoryW(path.as_mut_ptr(), path.len() as u32) } as usize;
    if len == 0 || len >= path.len() {
        return Err(io::Error::last_os_error());
    }
    Ok(PathBuf::from(OsString::from_wide(&path[..len])))
}
