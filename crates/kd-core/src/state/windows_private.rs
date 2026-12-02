use std::{
    ffi::c_void,
    fs::{self, File, OpenOptions},
    io,
    os::windows::{
        ffi::OsStrExt,
        fs::OpenOptionsExt,
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    path::Path,
    ptr, slice,
};

use windows_sys::Win32::{
    Foundation::{ERROR_SUCCESS, LocalFree},
    Security::{
        ACL, ACL_REVISION,
        Authorization::{
            ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
            GetSecurityInfo, SDDL_REVISION_1, SE_FILE_OBJECT, SetSecurityInfo,
        },
        DACL_SECURITY_INFORMATION, GetSecurityDescriptorDacl, GetTokenInformation, InitializeAcl,
        IsWellKnownSid, OWNER_SECURITY_INFORMATION, PROTECTED_DACL_SECURITY_INFORMATION, PSID,
        SID_AND_ATTRIBUTES, SetFileSecurityW, TOKEN_ELEVATION, TOKEN_GROUPS,
        TOKEN_INFORMATION_CLASS, TOKEN_QUERY, TOKEN_USER, TokenElevation, TokenGroups, TokenUser,
        UNPROTECTED_DACL_SECURITY_INFORMATION, WinBuiltinAdministratorsSid,
    },
    Storage::FileSystem::{
        BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
        FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ, FILE_SHARE_WRITE, GetFileInformationByHandle, READ_CONTROL, WRITE_DAC,
        WRITE_OWNER,
    },
    System::{
        SystemServices::SE_GROUP_ENABLED,
        Threading::{GetCurrentProcess, OpenProcessToken},
    },
};

use super::{needs_owner_repair, private_sddl};

pub(super) fn prepare_directory(directory: &Path, service: bool) -> io::Result<()> {
    if service {
        return protect_service_path(directory);
    }

    let token = current_token()?;
    let user_info = token_information(&token, TokenUser)?;
    // SAFETY: TokenUser filled the aligned buffer. The SID remains valid while it lives.
    let user = unsafe { (*user_info.as_ptr().cast::<TOKEN_USER>()).User.Sid };
    let descriptor = parse_sddl(&private_sddl(Some(&sid_string(user)?)))?;
    let mut dacl = ptr::null_mut();
    let mut present = 0;
    let mut defaulted = 0;
    // SAFETY: the descriptor is live and the DACL it owns contains the three explicit grants.
    check(unsafe {
        GetSecurityDescriptorDacl(descriptor.0, &mut present, &mut dacl, &mut defaulted)
    })?;

    // Resolve the configured root once, then hold it open while visiting its children.
    let directory = fs::canonicalize(directory)?;
    let file = open_security(&directory, WRITE_DAC)?;
    // SAFETY: the directory handle and the descriptor backing the DACL remain live.
    check_status(unsafe {
        SetSecurityInfo(
            file.as_raw_handle(),
            SE_FILE_OBJECT,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            ptr::null_mut(),
            ptr::null_mut(),
            dacl,
            ptr::null(),
        )
    })?;

    match is_elevated_admin(&token) {
        Ok(true) => repair_children(&directory, user),
        Ok(false) => {}
        Err(error) => {
            tracing::warn!(%error, "could not check elevation for data permission repair")
        }
    }
    Ok(())
}

pub(super) fn protect_state_file(path: &Path, service: bool) -> io::Result<()> {
    if service {
        return protect_service_path(path);
    }
    // The state directory is private. Keep its state files inheriting its ACL
    // across later starts, including files just repaired by prepare_directory.
    let file = open_security(path, WRITE_DAC | FILE_READ_ATTRIBUTES)?;
    let info = file_information(&file)?;
    if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 || info.nNumberOfLinks > 1 {
        return Ok(());
    }
    inherit_permissions(&file, None)
}

fn protect_service_path(path: &Path) -> io::Result<()> {
    let name: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let descriptor = parse_sddl(&private_sddl(None))?;
    // SAFETY: the path is NUL-terminated and the descriptor is live.
    check(unsafe {
        SetFileSecurityW(
            name.as_ptr(),
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            descriptor.0,
        )
    })
}

fn repair_children(directory: &Path, user: PSID) {
    let entries = match fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(error) => {
            warn_repair(directory, &error);
            return;
        }
    };
    for entry in entries {
        match entry {
            Ok(entry) => {
                let path = entry.path();
                if let Err(error) = repair_entry(&path, user) {
                    warn_repair(&path, &error);
                }
            }
            Err(error) => warn_repair(directory, &error),
        }
    }
}

fn repair_entry(path: &Path, user: PSID) -> io::Result<()> {
    let file = open_security(path, READ_CONTROL | FILE_READ_ATTRIBUTES)?;
    let info = file_information(&file)?;
    if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Ok(());
    }
    let directory = info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY != 0;
    // A hard link can name a file outside the data directory.
    if (directory || info.nNumberOfLinks == 1)
        && let Err(error) = repair_owner(&file, path, user)
    {
        warn_repair(path, &error);
    }
    if directory {
        repair_children(path, user);
    }
    Ok(())
}

fn repair_owner(file: &File, path: &Path, user: PSID) -> io::Result<()> {
    let mut owner = ptr::null_mut();
    let mut descriptor = ptr::null_mut();
    // SAFETY: the handle permits reading security information and the outputs are writable.
    check_status(unsafe {
        GetSecurityInfo(
            file.as_raw_handle(),
            SE_FILE_OBJECT,
            OWNER_SECURITY_INFORMATION,
            &mut owner,
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null_mut(),
            &mut descriptor,
        )
    })?;
    let _descriptor = LocalAllocation(descriptor);
    if needs_owner_repair(&sid_string(owner)?) {
        // The query handle keeps the same entry in place while opening it for the update.
        let writable = open_security(path, WRITE_DAC | WRITE_OWNER)?;
        inherit_permissions(&writable, Some(user))?;
    }
    Ok(())
}

fn inherit_permissions(file: &File, owner: Option<PSID>) -> io::Result<()> {
    let mut acl = ACL::default();
    // SAFETY: acl is a writable ACL header with room for zero explicit ACEs.
    check(unsafe { InitializeAcl(&mut acl, size_of::<ACL>() as u32, ACL_REVISION) })?;
    let mut flags = DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION;
    if owner.is_some() {
        flags |= OWNER_SECURITY_INFORMATION;
    }
    // SAFETY: the handle has the requested access and any owner SID is live.
    // The empty ACL removes explicit entries and Windows inherits the parent's ACEs.
    check_status(unsafe {
        SetSecurityInfo(
            file.as_raw_handle(),
            SE_FILE_OBJECT,
            flags,
            owner.unwrap_or(ptr::null_mut()),
            ptr::null_mut(),
            &acl,
            ptr::null(),
        )
    })
}

fn warn_repair(path: &Path, error: &io::Error) {
    tracing::warn!(path = %path.display(), %error, "could not repair data permissions");
}

fn open_security(path: &Path, access: u32) -> io::Result<File> {
    OpenOptions::new()
        // SetSecurityInfo reads the current descriptor to apply inheritance.
        .access_mode(access | READ_CONTROL)
        .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
}

fn file_information(file: &File) -> io::Result<BY_HANDLE_FILE_INFORMATION> {
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: file is open and info is a writable record.
    check(unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) })?;
    Ok(info)
}

fn current_token() -> io::Result<OwnedHandle> {
    let mut token = ptr::null_mut();
    // SAFETY: the pseudo-process handle and token out-pointer are valid.
    check(unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) })?;
    // SAFETY: OpenProcessToken transferred ownership of the handle.
    Ok(unsafe { OwnedHandle::from_raw_handle(token) })
}

fn token_information(
    token: &OwnedHandle,
    class: TOKEN_INFORMATION_CLASS,
) -> io::Result<Vec<usize>> {
    let mut length = 0;
    // SAFETY: a zero-sized query requests the required buffer length.
    unsafe {
        GetTokenInformation(
            token.as_raw_handle(),
            class,
            ptr::null_mut(),
            0,
            &mut length,
        )
    };
    let mut data = vec![0usize; (length as usize).div_ceil(size_of::<usize>())];
    // SAFETY: data is aligned for TOKEN_USER or TOKEN_GROUPS and holds at least length bytes.
    check(unsafe {
        GetTokenInformation(
            token.as_raw_handle(),
            class,
            data.as_mut_ptr().cast(),
            length,
            &mut length,
        )
    })?;
    Ok(data)
}

fn is_elevated_admin(token: &OwnedHandle) -> io::Result<bool> {
    let mut elevation = TOKEN_ELEVATION::default();
    let mut length = 0;
    // SAFETY: elevation is a correctly sized output for TokenElevation.
    check(unsafe {
        GetTokenInformation(
            token.as_raw_handle(),
            TokenElevation,
            (&mut elevation as *mut TOKEN_ELEVATION).cast(),
            size_of::<TOKEN_ELEVATION>() as u32,
            &mut length,
        )
    })?;
    if elevation.TokenIsElevated == 0 {
        return Ok(false);
    }
    let data = token_information(token, TokenGroups)?;
    let groups = data.as_ptr().cast::<TOKEN_GROUPS>();
    // SAFETY: TokenGroups fills a header followed by GroupCount aligned entries.
    let groups = unsafe {
        slice::from_raw_parts(
            ptr::addr_of!((*groups).Groups).cast::<SID_AND_ATTRIBUTES>(),
            (*groups).GroupCount as usize,
        )
    };
    Ok(groups.iter().any(|group| {
        // SAFETY: the SID is owned by the live TokenGroups buffer.
        group.Attributes & SE_GROUP_ENABLED as u32 != 0
            && unsafe { IsWellKnownSid(group.Sid, WinBuiltinAdministratorsSid) } != 0
    }))
}

fn sid_string(sid: PSID) -> io::Result<String> {
    let mut text = ptr::null_mut();
    // SAFETY: the caller keeps the SID live, and text is a writable out-pointer.
    check(unsafe { ConvertSidToStringSidW(sid, &mut text) })?;
    let _text = LocalAllocation(text.cast());
    let mut length = 0;
    // SAFETY: ConvertSidToStringSidW returns a NUL-terminated string.
    unsafe {
        while *text.add(length) != 0 {
            length += 1;
        }
        Ok(String::from_utf16_lossy(slice::from_raw_parts(
            text, length,
        )))
    }
}

fn parse_sddl(policy: &str) -> io::Result<LocalAllocation> {
    let sddl: Vec<u16> = policy.encode_utf16().chain(Some(0)).collect();
    let mut descriptor = ptr::null_mut();
    // SAFETY: sddl is NUL-terminated, and descriptor is a writable out-pointer.
    check(unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        )
    })?;
    Ok(LocalAllocation(descriptor))
}

struct LocalAllocation(*mut c_void);

impl Drop for LocalAllocation {
    fn drop(&mut self) {
        // SAFETY: this is the sole owner of a Win32 local allocation.
        unsafe { LocalFree(self.0) };
    }
}

fn check(result: i32) -> io::Result<()> {
    if result == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

fn check_status(status: u32) -> io::Result<()> {
    if status == ERROR_SUCCESS {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(status as i32))
    }
}
