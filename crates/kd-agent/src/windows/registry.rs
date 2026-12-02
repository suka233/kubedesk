use super::wide;
use crate::{
    config::Names,
    sas::{self, Registry, Value},
};
use std::{io, ptr};
use windows_sys::Win32::{
    Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS},
    System::Registry::*,
};

/// A predefined registry root; callers cannot pass arbitrary native pointers.
#[derive(Clone, Copy)]
pub enum Root {
    Machine,
    User,
}
impl Root {
    fn handle(self) -> HKEY {
        match self {
            Self::Machine => HKEY_LOCAL_MACHINE,
            Self::User => HKEY_CURRENT_USER,
        }
    }
}

pub struct Key(HKEY);
impl Drop for Key {
    fn drop(&mut self) {
        // SAFETY: this is an owned registry handle, never a predefined root.
        unsafe {
            RegCloseKey(self.0);
        }
    }
}

fn status(result: u32) -> io::Result<()> {
    if result == ERROR_SUCCESS {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(result as i32))
    }
}

impl Key {
    pub fn create(root: Root, path: &str) -> io::Result<Self> {
        let mut key = ptr::null_mut();
        // SAFETY: terminated path and writable outputs; no inherited handles.
        status(unsafe {
            RegCreateKeyExW(
                root.handle(),
                wide(path).as_ptr(),
                0,
                ptr::null(),
                0,
                KEY_READ | KEY_WRITE | KEY_WOW64_64KEY,
                ptr::null(),
                &mut key,
                ptr::null_mut(),
            )
        })?;
        Ok(Self(key))
    }
    pub fn open(root: Root, path: &str) -> io::Result<Self> {
        let mut key = ptr::null_mut();
        // SAFETY: terminated path, writable handle, native registry view.
        status(unsafe {
            RegOpenKeyExW(
                root.handle(),
                wide(path).as_ptr(),
                0,
                KEY_READ | KEY_WRITE | KEY_WOW64_64KEY,
                &mut key,
            )
        })?;
        Ok(Self(key))
    }
    pub fn get(&self, name: &str) -> io::Result<Option<Value>> {
        let name = wide(name);
        let mut kind = 0;
        let mut length = 0;
        // SAFETY: first query requests only the size and type.
        let result = unsafe {
            RegQueryValueExW(
                self.0,
                name.as_ptr(),
                ptr::null(),
                &mut kind,
                ptr::null_mut(),
                &mut length,
            )
        };
        if result == ERROR_FILE_NOT_FOUND {
            return Ok(None);
        }
        status(result)?;
        if length > 1_048_576 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "registry value too large",
            ));
        }
        let mut bytes = vec![0; length as usize];
        // SAFETY: buffer matches the size just queried; a concurrent change returns an error.
        status(unsafe {
            RegQueryValueExW(
                self.0,
                name.as_ptr(),
                ptr::null(),
                &mut kind,
                bytes.as_mut_ptr(),
                &mut length,
            )
        })?;
        bytes.truncate(length as usize);
        Ok(Some(Value { kind, bytes }))
    }
    pub fn set(&self, name: &str, value: Option<&Value>) -> io::Result<()> {
        if value.is_some_and(|value| value.bytes.len() > 1_048_576) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "registry value too large",
            ));
        }
        let name = wide(name);
        // SAFETY: live key and terminated value name; data remains live for the call.
        let result = unsafe {
            match value {
                Some(value) => RegSetValueExW(
                    self.0,
                    name.as_ptr(),
                    0,
                    value.kind,
                    value.bytes.as_ptr(),
                    value.bytes.len() as u32,
                ),
                None => RegDeleteValueW(self.0, name.as_ptr()),
            }
        };
        if result == ERROR_FILE_NOT_FOUND && value.is_none() {
            return Ok(());
        }
        status(result)?;
        // SAFETY: flushing an owned key makes the backup durable before policy mutation.
        status(unsafe { RegFlushKey(self.0) })
    }
    pub fn string(&self, name: &str) -> io::Result<Option<String>> {
        self.get(name)?
            .map(|value| {
                if value.kind != REG_SZ || value.bytes.len() % 2 != 0 {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "expected registry string",
                    ));
                }
                let mut chars: Vec<u16> = value
                    .bytes
                    .chunks_exact(2)
                    .map(|v| u16::from_le_bytes([v[0], v[1]]))
                    .collect();
                if chars.last() == Some(&0) {
                    chars.pop();
                }
                String::from_utf16(&chars)
                    .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))
            })
            .transpose()
    }
    pub fn set_string(&self, name: &str, value: Option<&str>) -> io::Result<()> {
        self.set(
            name,
            value
                .map(|text| Value {
                    kind: REG_SZ,
                    bytes: wide(text).iter().flat_map(|v| v.to_le_bytes()).collect(),
                })
                .as_ref(),
        )
    }
    pub fn delete_tree(root: Root, path: &str) -> io::Result<()> {
        // Open the native parent explicitly so 32-bit tools never choose another registry view.
        let (parent, name) = path.rsplit_once('\\').unwrap_or(("", path));
        let parent = Self::open(root, parent)?;
        // SAFETY: only the explicitly named product-owned subtree is removed.
        let result = unsafe { RegDeleteTreeW(parent.0, wide(name).as_ptr()) };
        if result == ERROR_FILE_NOT_FOUND {
            Ok(())
        } else {
            status(result)
        }
    }
}

pub struct SasStore {
    policy: Key,
    backup: Key,
}
impl SasStore {
    pub fn machine() -> io::Result<Self> {
        Ok(Self {
            policy: Key::create(Root::Machine, sas::POLICY_KEY)?,
            backup: Key::create(Root::Machine, &Names::default().install_key)?,
        })
    }
}
impl Registry for SasStore {
    fn policy(&self) -> io::Result<Option<Value>> {
        self.policy.get(sas::VALUE_NAME)
    }
    fn set_policy(&mut self, value: Option<&Value>) -> io::Result<()> {
        self.policy.set(sas::VALUE_NAME, value)
    }
    fn backup(&self) -> io::Result<Option<String>> {
        self.backup.string(sas::BACKUP_NAME)
    }
    fn set_backup(&mut self, value: Option<&str>) -> io::Result<()> {
        self.backup.set_string(sas::BACKUP_NAME, value)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn temporary_user_keys_restore_missing_dword_and_binary_values() {
        let path = format!(
            "Software\\{}\\Tests\\{}-{}",
            kd_core::build_config().application_id,
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        );
        let mut store = SasStore {
            policy: Key::create(Root::User, &format!("{path}\\Policy")).unwrap(),
            backup: Key::create(Root::User, &format!("{path}\\Backup")).unwrap(),
        };
        for original in [
            None,
            Some(Value::dword(2)),
            Some(Value {
                kind: REG_BINARY,
                bytes: vec![0, 255, 10],
            }),
        ] {
            store.set_policy(original.as_ref()).unwrap();
            sas::install(&mut store).unwrap();
            sas::install(&mut store).unwrap();
            sas::uninstall(&mut store).unwrap();
            assert_eq!(store.policy().unwrap(), original);
            assert!(store.backup().unwrap().is_none());
        }
        let original = Value {
            kind: REG_BINARY,
            bytes: vec![255; 131_072],
        };
        store.set_policy(Some(&original)).unwrap();
        assert!(sas::install(&mut store).is_err());
        assert_eq!(store.policy().unwrap(), Some(original));
        assert!(store.backup().unwrap().is_none());
        drop(store);
        Key::delete_tree(Root::User, &path).unwrap();
    }
}
