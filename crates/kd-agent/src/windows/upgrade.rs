use super::process::Token;
use anyhow::{Context, Result, ensure};
use std::{
    fs, io,
    mem::size_of,
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    path::{Path, PathBuf},
    time::Duration,
};
use windows_sys::Win32::{
    Foundation::{ERROR_NO_MORE_FILES, INVALID_HANDLE_VALUE, WAIT_OBJECT_0, WAIT_TIMEOUT},
    Globalization::{CSTR_EQUAL, CompareStringOrdinal},
    Storage::FileSystem::{
        FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
        FILE_READ_ATTRIBUTES, FILE_SHARE_READ, FILE_SHARE_WRITE, GetLongPathNameW,
    },
    System::{Diagnostics::ToolHelp::*, Threading::*},
};

/// Removes setup staging directories directly under the installed desktop directory.
pub fn cleanup_staging(desktop: &Path) -> Result<()> {
    // Keep the desktop directory open without delete sharing during cleanup.
    let directory = fs::OpenOptions::new()
        .access_mode(FILE_READ_ATTRIBUTES)
        .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(desktop)
        .with_context(|| format!("opening {}", desktop.display()))?;
    ensure!(
        is_plain_directory(&directory.metadata()?),
        "expected a plain desktop directory at {}",
        desktop.display()
    );

    let mut staging = Vec::new();
    for entry in fs::read_dir(desktop)? {
        let entry = entry?;
        let prefix = b".setup-";
        if entry
            .file_name()
            .as_encoded_bytes()
            .get(..prefix.len())
            .is_some_and(|name| name.eq_ignore_ascii_case(prefix))
            && is_plain_directory(&entry.metadata()?)
        {
            staging.push(entry.path());
        }
    }

    for path in staging {
        // Windows remove_dir_all removes nested links without traversing them.
        let mut removed = fs::remove_dir_all(&path);
        if removed
            .as_ref()
            .is_err_and(|error| error.kind() != io::ErrorKind::NotFound)
        {
            std::thread::sleep(Duration::from_millis(500));
            removed = fs::remove_dir_all(&path);
        }
        match removed {
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            result => result.with_context(|| format!("removing {}", path.display()))?,
        }
    }
    Ok(())
}

fn is_plain_directory(metadata: &fs::Metadata) -> bool {
    metadata.is_dir() && metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
}

/// Stops processes whose full image paths match the installed desktop executables.
pub fn close_desktop(executables: &[PathBuf]) -> io::Result<()> {
    let mut image = vec![0; 32_768];
    let paths = executables
        .iter()
        .map(|path| {
            let absolute = std::path::absolute(path)?;
            let wide: Vec<u16> = absolute.as_os_str().encode_wide().chain(Some(0)).collect();
            // SAFETY: buffers are distinct and the input is NUL-terminated.
            let count =
                unsafe { GetLongPathNameW(wide.as_ptr(), image.as_mut_ptr(), image.len() as u32) }
                    as usize;
            Ok(if count > 0 && count < image.len() {
                image[..count].to_vec()
            } else {
                wide[..wide.len() - 1].to_vec()
            })
        })
        .collect::<io::Result<Vec<_>>>()?;

    // An elevated installer can inspect apps owned by other logons. If this
    // privilege is unavailable, still use the process access already granted.
    let _ = Token::current().and_then(|token| token.enable_privilege("SeDebugPrivilege"));

    // SAFETY: this snapshot contains processes from all sessions.
    let snapshot = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
    if snapshot == INVALID_HANDLE_VALUE {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: the successful snapshot call transferred ownership of its handle.
    let snapshot = unsafe { OwnedHandle::from_raw_handle(snapshot) };
    let mut entry = PROCESSENTRY32W {
        dwSize: size_of::<PROCESSENTRY32W>() as u32,
        ..Default::default()
    };
    // SAFETY: the entry is correctly sized and the snapshot remains live.
    let mut found = unsafe { Process32FirstW(snapshot.as_raw_handle(), &mut entry) };
    while found != 0 {
        close_if_matching(entry.th32ProcessID, &paths, &mut image)?;
        // SAFETY: the same live snapshot and writable entry are reused.
        found = unsafe { Process32NextW(snapshot.as_raw_handle(), &mut entry) };
    }
    let error = io::Error::last_os_error();
    if error.raw_os_error() == Some(ERROR_NO_MORE_FILES as i32) {
        Ok(())
    } else {
        Err(error)
    }
}

fn close_if_matching(pid: u32, paths: &[Vec<u16>], image: &mut [u16]) -> io::Result<()> {
    // SAFETY: query, termination and waiting use the same handle, even if the
    // snapshot's process exited or its PID was reused before OpenProcess.
    let process = unsafe {
        OpenProcess(
            PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZATION_SYNCHRONIZE,
            0,
            pid,
        )
    };
    if process.is_null() {
        return Ok(());
    }
    // SAFETY: OpenProcess returned an owned handle.
    let process = unsafe { OwnedHandle::from_raw_handle(process) };
    let mut length = image.len() as u32;
    // SAFETY: the process handle and the writable buffer remain live.
    let read = unsafe {
        QueryFullProcessImageNameW(process.as_raw_handle(), 0, image.as_mut_ptr(), &mut length)
    };
    if read == 0
        || !paths
            .iter()
            .any(|path| same_path(path, &image[..length as usize]))
    {
        return Ok(());
    }

    // SAFETY: the exact image path was checked on this handle.
    let terminated = unsafe { TerminateProcess(process.as_raw_handle(), 0) };
    let error = (terminated == 0).then(io::Error::last_os_error);
    let timeout = if terminated == 0 { 0 } else { 5_000 };
    // SAFETY: the live handle has synchronize access.
    match unsafe { WaitForSingleObject(process.as_raw_handle(), timeout) } {
        WAIT_OBJECT_0 => Ok(()),
        WAIT_TIMEOUT => Err(error.unwrap_or_else(|| {
            io::Error::new(io::ErrorKind::TimedOut, "installed desktop did not exit")
        })),
        _ => Err(io::Error::last_os_error()),
    }
}

fn same_path(left: &[u16], right: &[u16]) -> bool {
    // SAFETY: both UTF-16 buffers are valid for their explicit lengths.
    unsafe {
        CompareStringOrdinal(
            left.as_ptr(),
            left.len() as i32,
            right.as_ptr(),
            right.len() as i32,
            1,
        ) == CSTR_EQUAL
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cleanup_only_removes_direct_staging_directories() {
        let root = tempfile::tempdir().unwrap();
        let desktop = root.path().join("desktop");
        let stale = desktop.join(".setup-stale");
        let current = desktop.join(".SETUP-current");
        let kept = [
            desktop.join("data/.setup-nested"),
            desktop.join(".setup"),
            root.path().join(".setup-sibling"),
        ];
        for path in [&stale, &current].into_iter().chain(&kept) {
            fs::create_dir_all(path).unwrap();
            fs::write(path.join("file"), b"payload").unwrap();
        }
        let matching_file = desktop.join(".setup-file");
        fs::write(&matching_file, b"keep").unwrap();

        cleanup_staging(&desktop).unwrap();
        cleanup_staging(&desktop).unwrap();

        assert!(!stale.exists());
        assert!(!current.exists());
        assert_eq!(fs::read(matching_file).unwrap(), b"keep");
        for path in kept {
            assert!(path.join("file").is_file());
        }
    }

    #[test]
    fn cleanup_preserves_junction_targets() {
        let root = tempfile::tempdir().unwrap();
        let desktop = root.path().join("desktop");
        let staging = desktop.join(".setup-stale");
        let outside = root.path().join("outside");
        fs::create_dir_all(&staging).unwrap();
        fs::create_dir(&outside).unwrap();
        let marker = outside.join("keep");
        fs::write(&marker, b"keep").unwrap();
        let direct = desktop.join(".setup-junction");
        for link in [&direct, &staging.join("junction")] {
            let output = std::process::Command::new("cmd.exe")
                .args(["/d", "/c", "mklink", "/j"])
                .arg(link)
                .arg(&outside)
                .output()
                .unwrap();
            assert!(output.status.success(), "{output:?}");
        }

        cleanup_staging(&desktop).unwrap();

        assert!(!staging.exists());
        assert!(direct.is_dir());
        assert!(cleanup_staging(&direct).is_err());
        assert_eq!(fs::read(marker).unwrap(), b"keep");
    }

    #[test]
    fn only_the_complete_windows_path_matches() {
        let installed: Vec<_> = r"C:\Program Files\Example\desktop\App.exe"
            .encode_utf16()
            .collect();
        for (path, matches) in [
            (r"c:\program files\example\Desktop\app.exe", true),
            (r"C:\Example\run\desktop\App.exe", false),
            (r"C:\Program Files\Example\desktop\Other.exe", false),
            (r"C:\Program Files\Example\desktop\App.exe.old", false),
        ] {
            assert_eq!(
                same_path(&installed, &path.encode_utf16().collect::<Vec<_>>()),
                matches
            );
        }
    }
}
