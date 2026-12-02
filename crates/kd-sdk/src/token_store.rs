use std::{
    io::{Read, Write},
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::Result;

#[derive(Serialize, Deserialize)]
struct Stored {
    server: String,
    refresh_token: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pending_claim: Option<String>,
}
impl Drop for Stored {
    fn drop(&mut self) {
        zeroize::Zeroize::zeroize(&mut self.refresh_token);
    }
}
pub(crate) struct Credentials {
    pub refresh: Zeroizing<String>,
    pub pending_claim: Option<String>,
}

pub(crate) struct TokenStore(PathBuf);
impl TokenStore {
    pub fn new(directory: &Path) -> Self {
        Self(directory.join("account.json"))
    }
    pub fn read(&self, server: &str) -> Result<Option<Credentials>> {
        match std::fs::symlink_metadata(&self.0) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error.into()),
            Ok(metadata) if !metadata.is_file() => {
                return Err(std::io::Error::other("Invalid account token file").into());
            }
            _ => {}
        }
        protect(&self.0)?;
        let mut bytes = Zeroizing::new(Vec::new());
        std::fs::File::open(&self.0)?
            .take(16385)
            .read_to_end(&mut bytes)?;
        let mut stored: Stored = serde_json::from_slice(&bytes)
            .map_err(|_| std::io::Error::other("Invalid account token file"))?;
        Ok((stored.server == server).then(|| Credentials {
            refresh: Zeroizing::new(std::mem::take(&mut stored.refresh_token)),
            pending_claim: stored.pending_claim.take(),
        }))
    }
    pub fn write(&self, server: &str, refresh: &str, pending_claim: Option<&str>) -> Result<()> {
        let directory = self.0.parent().expect("token parent");
        std::fs::create_dir_all(directory)?;
        let mut file = tempfile::NamedTempFile::new_in(directory)?;
        // Set the ACL before any credential bytes reach the temporary file.
        protect(file.path())?;
        let stored = Stored {
            server: server.into(),
            refresh_token: refresh.into(),
            pending_claim: pending_claim.map(str::to_owned),
        };
        let encoded = Zeroizing::new(serde_json::to_vec(&stored).expect("serializable token"));
        file.write_all(&encoded)?;
        file.as_file().sync_all()?;
        file.persist(&self.0).map_err(|error| error.error)?;
        Ok(())
    }
    pub fn clear(&self, server: &str) -> Result<()> {
        if self.read(server)?.is_none() {
            return Ok(());
        }
        match std::fs::remove_file(&self.0) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error.into()),
        }
    }
}
#[cfg(unix)]
fn protect(path: &Path) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    Ok(std::fs::set_permissions(
        path,
        std::fs::Permissions::from_mode(0o600),
    )?)
}
#[cfg(windows)]
fn protect(path: &Path) -> Result<()> {
    use std::{os::windows::ffi::OsStrExt, ptr};
    use windows_sys::Win32::{
        Foundation::{CloseHandle, LocalFree},
        Security::{
            Authorization::{
                ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
                SDDL_REVISION_1,
            },
            DACL_SECURITY_INFORMATION, GetTokenInformation, PROTECTED_DACL_SECURITY_INFORMATION,
            SetFileSecurityW, TOKEN_QUERY, TOKEN_USER, TokenUser,
        },
        System::Threading::{GetCurrentProcess, OpenProcessToken},
    };
    // SAFETY: process/token handles and buffers remain valid throughout each call;
    // all returned handles and LocalAlloc strings are released on every path.
    unsafe {
        let mut token = ptr::null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        let mut size = 0;
        GetTokenInformation(token, TokenUser, ptr::null_mut(), 0, &mut size);
        let mut buffer = vec![0usize; (size as usize).div_ceil(std::mem::size_of::<usize>())];
        let result = GetTokenInformation(
            token,
            TokenUser,
            buffer.as_mut_ptr().cast(),
            size,
            &mut size,
        );
        let error = std::io::Error::last_os_error();
        CloseHandle(token);
        if result == 0 {
            return Err(error.into());
        }
        let user = &*buffer.as_ptr().cast::<TOKEN_USER>();
        let mut sid = ptr::null_mut();
        if ConvertSidToStringSidW(user.User.Sid, &mut sid) == 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        let mut length = 0;
        while *sid.add(length) != 0 {
            length += 1;
        }
        let sid_text = String::from_utf16_lossy(std::slice::from_raw_parts(sid, length));
        LocalFree(sid.cast());
        let policy: Vec<u16> = format!("D:P(A;;FA;;;{sid_text})\0")
            .encode_utf16()
            .collect();
        let mut descriptor = ptr::null_mut();
        if ConvertStringSecurityDescriptorToSecurityDescriptorW(
            policy.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        ) == 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        let name: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
        let result = SetFileSecurityW(
            name.as_ptr(),
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            descriptor,
        );
        let error = std::io::Error::last_os_error();
        LocalFree(descriptor);
        if result == 0 {
            return Err(error.into());
        }
    }
    Ok(())
}
