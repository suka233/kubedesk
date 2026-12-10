use std::{
    ffi::OsString,
    io,
    os::windows::{ffi::OsStringExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    ptr::null_mut,
};

use windows_sys::Win32::{
    Foundation::ERROR_SUCCESS,
    System::{
        Registry::{HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RRF_SUBKEY_WOW6464KEY, RegGetValueW},
        Threading::{CREATE_NEW_PROCESS_GROUP, CREATE_NO_WINDOW},
    },
};

pub(super) fn handoff_registered(installer: &Path, version: &str) -> crate::Result<()> {
    let key = format!(
        r"Software\Microsoft\Windows\CurrentVersion\Uninstall\{}",
        crate::build_config().application_id
    );
    let key: Vec<u16> = key.encode_utf16().chain([0]).collect();
    let directory = registered_path(&key, "InstallLocation")?;
    let executable = registered_path(&key, "DesktopExecutable")?;
    handoff(installer, &directory, &executable, version)
}

fn registered_path(key: &[u16], value: &str) -> io::Result<PathBuf> {
    let value: Vec<u16> = value.encode_utf16().chain([0]).collect();
    let mut buffer = vec![0u16; 32768];
    let mut bytes = (buffer.len() * size_of::<u16>()) as u32;
    // SAFETY: key and value are NUL-terminated, and buffer is writable for bytes bytes.
    let status = unsafe {
        RegGetValueW(
            HKEY_LOCAL_MACHINE,
            key.as_ptr(),
            value.as_ptr(),
            RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
            null_mut(),
            buffer.as_mut_ptr().cast(),
            &mut bytes,
        )
    };
    if status != ERROR_SUCCESS {
        return Err(io::Error::from_raw_os_error(status as i32));
    }
    buffer.truncate(bytes as usize / size_of::<u16>());
    let path = PathBuf::from(OsString::from_wide(
        buffer.strip_suffix(&[0]).unwrap_or(&buffer),
    ));
    if !path.is_absolute() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "installation registration must contain an absolute path",
        ));
    }
    Ok(path)
}

/// Launches the installer worker. The caller keeps the staged installer alive on success.
pub(super) fn handoff(
    installer: &Path,
    directory: &Path,
    executable: &Path,
    version: &str,
) -> crate::Result<()> {
    let script = installer.with_extension("ps1");
    std::fs::write(
        &script,
        include_bytes!("../../../../tools/release/apply-windows.ps1"),
    )?;
    Command::new("powershell.exe")
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(&script)
        .arg("-Installer")
        .arg(installer)
        .arg("-InstallDirectory")
        .arg(directory)
        .arg("-Application")
        .arg(executable)
        .arg("-ApplicationId")
        .arg(crate::build_config().application_id)
        .arg("-ParentProcess")
        .arg(std::process::id().to_string())
        .arg("-Version")
        .arg(version)
        .creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    Ok(())
}
