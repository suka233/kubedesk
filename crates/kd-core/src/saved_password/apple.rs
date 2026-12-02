use std::io;

use security_framework::passwords::{
    PasswordOptions, delete_generic_password_options, generic_password,
};
use security_framework_sys::base::errSecItemNotFound;
use zeroize::Zeroizing;

use super::SavedPassword;

impl SavedPassword {
    fn options(&self) -> PasswordOptions {
        let mut options = PasswordOptions::new_generic_password(&service(), &self.account);
        options.set_access_synchronized(Some(false));
        options
    }

    pub(super) fn read_bytes(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        match generic_password(self.options()) {
            Ok(bytes) => Ok(Some(Zeroizing::new(bytes))),
            Err(error) if error.code() == errSecItemNotFound => Ok(None),
            Err(error) => Err(io::Error::other(error)),
        }
    }

    #[cfg(target_os = "macos")]
    pub(super) fn write_bytes(&self, bytes: &[u8]) -> io::Result<()> {
        security_framework::passwords::set_generic_password_options(bytes, self.options())
            .map_err(io::Error::other)
    }

    #[cfg(target_os = "ios")]
    pub(super) fn write_bytes(&self, bytes: &[u8]) -> io::Result<()> {
        use core_foundation::{
            base::TCFType, boolean::CFBoolean, data::CFData, dictionary::CFDictionary,
            string::CFString,
        };
        use security_framework::access_control::{ProtectionMode, SecAccessControl};
        use security_framework_sys::{
            base::{errSecDuplicateItem, errSecSuccess},
            item::{
                kSecAttrAccessControl, kSecAttrAccount, kSecAttrService, kSecAttrSynchronizable,
                kSecClass, kSecClassGenericPassword, kSecValueData,
            },
            keychain_item::{SecItemAdd, SecItemUpdate},
        };

        // SAFETY: the keys and class values are immutable Security Framework constants.
        let (mut attributes, value_key, access_control_key) = unsafe {
            let key = |value| CFString::wrap_under_get_rule(value);
            (
                vec![
                    (key(kSecClass), key(kSecClassGenericPassword).into_CFType()),
                    (
                        key(kSecAttrService),
                        CFString::new(&service()).into_CFType(),
                    ),
                    (
                        key(kSecAttrAccount),
                        CFString::new(&self.account).into_CFType(),
                    ),
                    (
                        key(kSecAttrSynchronizable),
                        CFBoolean::false_value().into_CFType(),
                    ),
                ],
                key(kSecValueData),
                key(kSecAttrAccessControl),
            )
        };
        let query = CFDictionary::from_CFType_pairs(&attributes);
        let value = (value_key, CFData::from_buffer(bytes).into_CFType());
        let protection = SecAccessControl::create_with_protection(
            Some(ProtectionMode::AccessibleWhenUnlockedThisDeviceOnly),
            0,
        )
        .map_err(io::Error::other)?;
        attributes.extend([
            value.clone(),
            (access_control_key, protection.into_CFType()),
        ]);
        let add = CFDictionary::from_CFType_pairs(&attributes);
        // SAFETY: all dictionaries and values are owned through the synchronous calls.
        let status = unsafe {
            let status = SecItemAdd(add.as_concrete_TypeRef(), std::ptr::null_mut());
            if status == errSecDuplicateItem {
                let update = CFDictionary::from_CFType_pairs(&[value]);
                SecItemUpdate(query.as_concrete_TypeRef(), update.as_concrete_TypeRef())
            } else {
                status
            }
        };
        if status == errSecSuccess {
            Ok(())
        } else {
            Err(io::Error::other(
                security_framework::base::Error::from_code(status),
            ))
        }
    }

    pub(super) fn delete(&self) -> io::Result<()> {
        match delete_generic_password_options(self.options()) {
            Ok(()) => Ok(()),
            Err(error) if error.code() == errSecItemNotFound => Ok(()),
            Err(error) => Err(io::Error::other(error)),
        }
    }
}

fn service() -> String {
    format!("{}.saved-password", crate::build_config().application_id)
}
