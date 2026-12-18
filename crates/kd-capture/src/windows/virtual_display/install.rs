use std::{os::windows::ffi::OsStrExt, path::Path};

use windows::{
    Win32::{
        Devices::{
            DeviceAndDriverInstallation::*,
            Properties::{DEVPKEY_Device_DriverInfPath, DEVPROPTYPE},
        },
        Foundation::{
            ERROR_AUTHENTICODE_DISALLOWED, ERROR_AUTHENTICODE_PUBLISHER_NOT_TRUSTED,
            ERROR_AUTHENTICODE_TRUST_NOT_ESTABLISHED, ERROR_AUTHENTICODE_TRUSTED_PUBLISHER,
            ERROR_NO_MORE_ITEMS, ERROR_NO_SUCH_DEVINST, GetLastError,
        },
    },
    core::{BOOL, GUID, HRESULT, PCWSTR, w},
};

use crate::{CaptureError, Result};

const DISPLAY_CLASS: GUID = GUID::from_u128(0x4d36e968_e325_11ce_bfc1_08002be10318);
const INSTANCE: PCWSTR = w!("ROOT\\KubeDeskVirtualDisplay\\0000");
const HARDWARE: &str = "ROOT\\KubeDeskVirtualDisplay";

struct Devices(HDEVINFO);

impl Drop for Devices {
    fn drop(&mut self) {
        // SAFETY: The set is owned by this guard.
        unsafe {
            let _ = SetupDiDestroyDeviceInfoList(self.0);
        }
    }
}

/// Checks for a driver bound to the root adapter without opening its control interface.
pub fn adapter_installed() -> bool {
    let mut node = 0;
    let mut property_type = DEVPROPTYPE::default();
    let mut bytes = 0;
    // SAFETY: The instance ID is NUL-terminated and the outputs are writable.
    unsafe {
        CM_Locate_DevNodeW(&mut node, INSTANCE, CM_LOCATE_DEVNODE_NORMAL) == CR_SUCCESS
            && CM_Get_DevNode_PropertyW(
                node,
                &DEVPKEY_Device_DriverInfPath,
                &mut property_type,
                None,
                &mut bytes,
                0,
            ) == CR_BUFFER_SMALL
    }
}

/// Verifies the catalog association and silent-install publisher trust for a driver INF.
pub fn verify_package_signature(inf: &Path) -> Result<()> {
    let inf: Vec<_> = inf.as_os_str().encode_wide().chain([0]).collect();
    let mut signer = SP_INF_SIGNER_INFO_V2_W {
        cbSize: size_of::<SP_INF_SIGNER_INFO_V2_W>() as u32,
        ..Default::default()
    };
    // SAFETY: The path is NUL-terminated and the signer structure has the correct size.
    let status = unsafe {
        if SetupVerifyInfFileW(PCWSTR(inf.as_ptr()), None, &mut signer).as_bool() {
            return Ok(());
        }
        GetLastError()
    };
    match status {
        ERROR_AUTHENTICODE_TRUSTED_PUBLISHER => Ok(()),
        ERROR_AUTHENTICODE_TRUST_NOT_ESTABLISHED
        | ERROR_AUTHENTICODE_PUBLISHER_NOT_TRUSTED
        | ERROR_AUTHENTICODE_DISALLOWED => Err(CaptureError::PermissionDenied),
        status => Err(CaptureError::Platform(format!(
            "SetupVerifyInfFileW returned 0x{:08x}",
            status.0
        ))),
    }
}

/// Registers the root device and selects the staged driver INF with UI suppressed.
/// Returns whether PnP requested a restart.
pub fn install_device(inf: &Path) -> Result<bool> {
    let inf =
        std::path::absolute(inf).map_err(|error| CaptureError::InvalidInput(error.to_string()))?;
    if !inf.is_file() {
        return Err(CaptureError::InvalidInput(
            "virtual display INF could not be opened".into(),
        ));
    }
    let inf: Vec<_> = inf.as_os_str().encode_wide().chain([0]).collect();
    // SAFETY: All SetupAPI structures have valid sizes and strings are NUL-terminated.
    unsafe { register(PCWSTR(inf.as_ptr())) }
        .map_err(|error| CaptureError::Platform(error.to_string()))
}

unsafe fn register(inf: PCWSTR) -> windows::core::Result<bool> {
    // SAFETY: The caller keeps the INF path live. This function owns the local device information set.
    unsafe {
        let set = Devices(SetupDiCreateDeviceInfoList(Some(&DISPLAY_CLASS), None)?);
        let mut device = SP_DEVINFO_DATA {
            cbSize: size_of::<SP_DEVINFO_DATA>() as u32,
            ..Default::default()
        };
        let created = match SetupDiOpenDeviceInfoW(set.0, INSTANCE, None, 0, Some(&mut device)) {
            Ok(()) => false,
            Err(error) if error.code() == HRESULT::from_win32(ERROR_NO_SUCH_DEVINST.0) => {
                SetupDiCreateDeviceInfoW(
                    set.0,
                    INSTANCE,
                    &DISPLAY_CLASS,
                    w!("KubeDesk Virtual Display Adapter"),
                    None,
                    SETUP_DI_DEVICE_CREATION_FLAGS(0),
                    Some(&mut device),
                )?;
                let hardware_ids: Vec<_> = HARDWARE
                    .encode_utf16()
                    .chain([0, 0])
                    .flat_map(u16::to_le_bytes)
                    .collect();
                SetupDiSetDeviceRegistryPropertyW(
                    set.0,
                    &mut device,
                    SPDRP_HARDWAREID,
                    Some(&hardware_ids),
                )?;
                SetupDiCallClassInstaller(DIF_REGISTERDEVICE, set.0, Some(&device))?;
                true
            }
            Err(error) => return Err(error),
        };
        let hardware: Vec<_> = HARDWARE.encode_utf16().chain([0]).collect();
        let mut restart = BOOL::default();
        let update = UpdateDriverForPlugAndPlayDevicesW(
            None,
            PCWSTR(hardware.as_ptr()),
            inf,
            INSTALLFLAG_NONINTERACTIVE,
            Some(&mut restart),
        );
        match update {
            Ok(()) => Ok(restart.as_bool()),
            // SetupAPI leaves an already installed, better-ranked package in place.
            Err(error)
                if !created && error.code() == HRESULT::from_win32(ERROR_NO_MORE_ITEMS.0) =>
            {
                Ok(false)
            }
            Err(error) => {
                if created {
                    let _ = SetupDiCallClassInstaller(DIF_REMOVE, set.0, Some(&device));
                }
                Err(error)
            }
        }
    }
}
