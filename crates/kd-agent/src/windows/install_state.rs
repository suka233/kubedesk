use anyhow::{Context, Result, ensure};
use kd_core::internal::kd_crypto::PublicIdentity;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read},
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Component, Path, Prefix},
    ptr,
};
use windows_sys::Win32::{
    Foundation::{ERROR_ALREADY_EXISTS, ERROR_SUCCESS, LocalFree},
    Security::{
        Authorization::{
            ConvertStringSecurityDescriptorToSecurityDescriptorW, GetNamedSecurityInfoW,
            SDDL_REVISION_1, SE_FILE_OBJECT,
        },
        IsWellKnownSid, OWNER_SECURITY_INFORMATION, SECURITY_ATTRIBUTES,
        WinBuiltinAdministratorsSid, WinLocalSystemSid,
    },
    Storage::FileSystem::{
        CreateDirectoryW, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT, GetDriveTypeW,
    },
};

fn check_local_directory(directory: &Path) -> Result<()> {
    ensure!(
        matches!(directory.components().next(), Some(Component::Prefix(prefix))
            if matches!(prefix.kind(), Prefix::Disk(_)))
            && directory.is_absolute()
            && !directory
                .components()
                .any(|part| part == Component::ParentDir),
        "a local absolute directory is required"
    );
    let drive = directory
        .ancestors()
        .take_while(|path| path.has_root())
        .last()
        .context("missing local drive")?;
    let drive = wide_path(drive);
    // SAFETY: the drive path is NUL-terminated. DRIVE_FIXED is 3.
    ensure!(
        unsafe { GetDriveTypeW(drive.as_ptr()) } == 3,
        "a local fixed drive is required"
    );
    for path in directory.ancestors().take_while(|path| path.has_root()) {
        match fs::symlink_metadata(path) {
            Ok(info) => ensure!(
                info.is_dir() && info.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0,
                "installation state directories must not contain reparse points"
            ),
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
    }
    Ok(())
}

fn wide_path(path: &Path) -> Vec<u16> {
    path.as_os_str().encode_wide().chain(Some(0)).collect()
}

pub(super) fn prepare_service_directory(directory: &Path) -> Result<()> {
    check_local_directory(directory)?;
    let path = wide_path(directory);
    if !directory.exists() {
        fs::create_dir_all(directory.parent().context("missing service data parent")?)?;
        let policy = super::wide("O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)");
        let mut descriptor = ptr::null_mut();
        // SAFETY: the descriptor is freed after the synchronous directory creation.
        unsafe {
            if ConvertStringSecurityDescriptorToSecurityDescriptorW(
                policy.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                ptr::null_mut(),
            ) == 0
            {
                return Err(std::io::Error::last_os_error().into());
            }
            let security = SECURITY_ATTRIBUTES {
                nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: descriptor,
                bInheritHandle: 0,
            };
            let created = CreateDirectoryW(path.as_ptr(), &security);
            let error = std::io::Error::last_os_error();
            LocalFree(descriptor);
            if created == 0 && error.raw_os_error() != Some(ERROR_ALREADY_EXISTS as i32) {
                return Err(error.into());
            }
        }
    }
    // A standard user can pre-create a child of ProgramData. Only adopt state
    // in a directory already owned by the service or an administrator group.
    let mut owner = ptr::null_mut();
    let mut descriptor = ptr::null_mut();
    // SAFETY: out-pointers are writable. The owner SID is part of the descriptor.
    let trusted = unsafe {
        let status = GetNamedSecurityInfoW(
            path.as_ptr(),
            SE_FILE_OBJECT,
            OWNER_SECURITY_INFORMATION,
            &mut owner,
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null_mut(),
            &mut descriptor,
        );
        let trusted = status == ERROR_SUCCESS
            && !owner.is_null()
            && (IsWellKnownSid(owner, WinBuiltinAdministratorsSid) != 0
                || IsWellKnownSid(owner, WinLocalSystemSid) != 0);
        if !descriptor.is_null() {
            LocalFree(descriptor);
        }
        trusted
    };
    ensure!(
        trusted,
        "service data directory must be owned by Administrators or SYSTEM"
    );
    Ok(())
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Route {
    server: String,
    proxy: Option<String>,
    // Stored with the core settings: `unattended` in agent.toml is an
    // administrator lock, while the user can still change this choice.
    #[serde(skip_serializing)]
    unattended: kd_core::ApprovalMode,
    #[serde(skip_serializing)]
    pin: Option<[u8; 32]>,
}

fn open_source(path: &Path, write: bool) -> Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .write(write)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let info = file.metadata()?;
    ensure!(
        info.is_file() && info.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0,
        "portable state must be stored in ordinary files"
    );
    Ok(file)
}

pub(super) fn read_source(path: &Path, limit: u64) -> Result<Vec<u8>> {
    let file = open_source(path, false)?;
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() as u64 <= limit,
        "portable state file is too large"
    );
    Ok(bytes)
}

pub(super) fn adopt(directory: &Path, source: &Path) -> Result<()> {
    // Existing and previously preserved service state takes precedence. The
    // embedded state loader also recognizes an interrupted identity import.
    let embedding = directory.join("embedding");
    if directory.join("identity.key").exists() || embedding.exists() {
        return Ok(());
    }
    check_local_directory(source)?;
    let lock = open_source(&source.join("state.lock"), true)?;
    lock.try_lock()
        .context("close the portable app before adopting its state")?;
    let seed = read_source(&source.join("identity.key"), 32)?;
    ensure!(seed.len() == 32, "invalid portable identity");
    let settings = read_source(&source.join("settings.toml"), 1024 * 1024)?;
    let mut settings: toml::Table = toml::from_str(std::str::from_utf8(&settings)?)?;
    let route_path = source.join("install-route.json");
    let route = if route_path.exists() {
        let route: Route = serde_json::from_slice(&read_source(&route_path, 8192)?)?;
        if let Some(proxy) = &route.proxy {
            proxy.parse::<kd_core::ProxyConfig>()?;
        }
        if let Some(pin) = route.pin {
            PublicIdentity::from_bytes(pin)?;
            let pins = settings
                .entry("server_pins")
                .or_insert_with(|| toml::Value::Table(toml::Table::new()))
                .as_table_mut()
                .context("invalid portable server pin table")?;
            pins.insert(route.server.clone(), toml::Value::try_from(pin)?);
        }
        settings.insert(
            "approval_mode".into(),
            toml::Value::try_from(route.unattended)?,
        );
        Some(route)
    } else {
        None
    };

    let staging = directory.join(".installing-state");
    if staging.exists() {
        fs::remove_dir_all(&staging)?;
    }
    fs::create_dir(&staging)?;
    fs::write(staging.join("identity.key"), seed)?;
    fs::write(staging.join("settings.toml"), toml::to_string(&settings)?)?;
    if let Some(route) = route
        && !directory.join("agent.toml").exists()
    {
        let staged_route = directory.join(".installing-agent.toml");
        fs::write(&staged_route, toml::to_string(&route)?)?;
        fs::rename(staged_route, directory.join("agent.toml"))?;
    }
    // Publish the identity and its registration settings together. The core
    // imports this pair into the service's canonical state on first start.
    fs::rename(staging, embedding)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_core::internal::kd_crypto::DeviceIdentity;

    fn portable_fixture(source: &Path) -> [u8; 32] {
        let pin = DeviceIdentity::from_seed([20; 32])
            .public_identity()
            .to_bytes();
        fs::write(source.join("state.lock"), []).unwrap();
        fs::write(source.join("identity.key"), [10; 32]).unwrap();
        fs::write(
            source.join("settings.toml"),
            "device_name = 'Office'\n[registrations]\n'https://example.com' = 'device-one'\n",
        )
        .unwrap();
        fs::write(
            source.join("install-route.json"),
            serde_json::json!({
                "server": "https://example.com",
                "unattended": "alwaysConfirm",
                "proxy": "socks5://example.com:1080",
                "pin": pin,
            })
            .to_string(),
        )
        .unwrap();
        pin
    }

    #[test]
    fn imports_identity_registration_and_route_together_and_preserves_existing_service() {
        let source = tempfile::tempdir().unwrap();
        let destination = tempfile::tempdir().unwrap();
        let pin = portable_fixture(source.path());

        adopt(destination.path(), source.path()).unwrap();
        let imported = destination.path().join("embedding");
        assert_eq!(fs::read(imported.join("identity.key")).unwrap(), [10; 32]);
        let settings: toml::Table =
            toml::from_str(&fs::read_to_string(imported.join("settings.toml")).unwrap()).unwrap();
        assert_eq!(
            settings["registrations"]["https://example.com"].as_str(),
            Some("device-one")
        );
        assert_eq!(
            settings["server_pins"]["https://example.com"],
            toml::Value::try_from(pin).unwrap()
        );
        let route = crate::config::Settings::load(destination.path()).unwrap();
        assert_eq!(route.server.as_deref(), Some("https://example.com"));
        assert!(route.proxy.is_some());
        assert_eq!(route.unattended, None);
        assert_eq!(settings["approval_mode"].as_str(), Some("alwaysConfirm"));

        fs::write(source.path().join("identity.key"), [11; 32]).unwrap();
        adopt(destination.path(), source.path()).unwrap();
        assert_eq!(fs::read(imported.join("identity.key")).unwrap(), [10; 32]);
    }

    #[test]
    fn leaves_service_state_empty_while_portable_state_is_locked() {
        let source = tempfile::tempdir().unwrap();
        let destination = tempfile::tempdir().unwrap();
        portable_fixture(source.path());
        let active = open_source(&source.path().join("state.lock"), true).unwrap();
        active.try_lock().unwrap();

        assert!(adopt(destination.path(), source.path()).is_err());
        assert_eq!(fs::read_dir(destination.path()).unwrap().count(), 0);
        drop(active);
        adopt(destination.path(), source.path()).unwrap();
    }
}
