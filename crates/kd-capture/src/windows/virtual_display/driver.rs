use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};

use windows::{
    Win32::{
        Devices::DeviceAndDriverInstallation::*,
        Foundation::{
            ERROR_ACCESS_DENIED, ERROR_NOT_ENOUGH_QUOTA, GENERIC_READ, GENERIC_WRITE, HANDLE,
        },
        Storage::FileSystem::{
            CreateFileW, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING, SECURITY_IDENTIFICATION,
            SECURITY_SQOS_PRESENT,
        },
        System::IO::DeviceIoControl,
    },
    core::{Error as WindowsError, GUID, HRESULT, PCWSTR},
};

use super::model::{Endpoint, Mode, Record, inventory, ioctl};
use super::open_trace;
use crate::{CaptureError, Result};

const INTERFACE: GUID = GUID::from_u128(0xc70b78b9_89db_4b14_bd2c_05da42a37923);
const OPEN_OPERATION: &str = "could not open the virtual display driver control interface";
const ADD: u32 = ioctl(0x800);
const REMOVE: u32 = ioctl(0x801);
const RESIZE: u32 = ioctl(0x802);
const LIST: u32 = ioctl(0x803);

pub(super) struct Driver(OwnedHandle);

impl Driver {
    pub(super) fn open() -> Result<Self> {
        let flags = CM_GET_DEVICE_INTERFACE_LIST_PRESENT;
        for _ in 0..3 {
            let mut len = 0;
            // SAFETY: The interface class and length output are live. A null device selects all.
            let status = unsafe {
                CM_Get_Device_Interface_List_SizeW(&mut len, &INTERFACE, PCWSTR::null(), flags)
            };
            if status != CR_SUCCESS {
                return Err(CaptureError::Platform(format!(
                    "enumerating the virtual display adapter returned {status:?}"
                )));
            }
            if len <= 1 {
                return Err(CaptureError::Unsupported);
            }
            let mut paths = vec![0; len as usize];
            // SAFETY: The output is writable and the size is in UTF-16 code units.
            let status = unsafe {
                CM_Get_Device_Interface_ListW(&INTERFACE, PCWSTR::null(), &mut paths, flags)
            };
            if status == CR_BUFFER_SMALL {
                continue;
            }
            if status != CR_SUCCESS {
                return Err(CaptureError::Platform(format!(
                    "reading the virtual display interface returned {status:?}"
                )));
            }
            let mut names = paths
                .split(|ch| *ch == 0)
                .take_while(|name| !name.is_empty());
            let Some(first) = names.next() else {
                return Err(CaptureError::Unsupported);
            };
            if names.next().is_some() {
                return Err(CaptureError::Platform(
                    "multiple virtual display adapter devices are registered".into(),
                ));
            }
            // SAFETY: The first path is null-terminated in the MULTI_SZ buffer.
            let handle = unsafe {
                CreateFileW(
                    PCWSTR(first.as_ptr()),
                    (GENERIC_READ | GENERIC_WRITE).0,
                    FILE_SHARE_READ | FILE_SHARE_WRITE,
                    None,
                    OPEN_EXISTING,
                    SECURITY_IDENTIFICATION | SECURITY_SQOS_PRESENT,
                    None,
                )
            };
            open_trace::write(handle.as_ref().err().map_or(HRESULT(0), WindowsError::code));
            let handle = handle.map_err(|error| {
                if error.code() == HRESULT::from_win32(ERROR_ACCESS_DENIED.0) {
                    CaptureError::PermissionDenied
                } else {
                    platform_error(OPEN_OPERATION, error)
                }
            })?;
            // SAFETY: A successful CreateFileW transfers ownership of the device handle.
            return Ok(Self(unsafe { OwnedHandle::from_raw_handle(handle.0) }));
        }
        Err(CaptureError::Timeout(
            "enumerating the virtual display adapter",
        ))
    }

    fn control<const N: usize>(&self, code: u32, input: &[u8]) -> Result<[u8; N]> {
        let mut result = [0; N];
        let mut written = 0;
        // SAFETY: The input and output buffers cover their lengths and the handle is synchronous.
        unsafe {
            DeviceIoControl(
                HANDLE(self.0.as_raw_handle()),
                code,
                (!input.is_empty()).then_some(input.as_ptr().cast()),
                input.len() as u32,
                (N != 0).then_some(result.as_mut_ptr().cast()),
                N as u32,
                Some(&mut written),
                None,
            )
        }
        .map_err(|error| {
            if error.code() == HRESULT::from_win32(ERROR_NOT_ENOUGH_QUOTA.0) {
                CaptureError::VirtualDisplayLimit
            } else {
                platform_error(&format!("virtual display driver IOCTL 0x{code:08X}"), error)
            }
        })?;
        if written as usize != N {
            return Err(CaptureError::Platform(
                "truncated virtual display driver response".into(),
            ));
        }
        Ok(result)
    }

    pub(super) fn list(&self) -> Result<Vec<Record>> {
        inventory(self.control(LIST, &[])?)
    }

    pub(super) fn add(&self, slot: u32, mode: Mode) -> Result<Endpoint> {
        Endpoint::from_response(self.control(ADD, &Record { slot, mode }.request())?)
    }

    pub(super) fn resize(&self, slot: u32, mode: Mode) -> Result<Endpoint> {
        Endpoint::from_response(self.control(RESIZE, &Record { slot, mode }.request())?)
    }

    pub(super) fn remove(&self, display: Record) -> Result<()> {
        self.control::<0>(REMOVE, &display.request()).map(|_| ())
    }
}

fn platform_error(operation: &str, error: WindowsError) -> CaptureError {
    let status = error.code().0 as u32;
    let detail = if status >> 16 == 0x8007 {
        // HRESULT_FROM_WIN32 puts the Win32 error number in the low word.
        std::io::Error::from_raw_os_error((status & 0xffff) as i32).to_string()
    } else {
        error.to_string()
    };
    CaptureError::Platform(format!("{operation}: {detail}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_denial_reports_the_operation_and_win32_error() {
        let error = WindowsError::from_hresult(HRESULT::from_win32(ERROR_ACCESS_DENIED.0));
        let CaptureError::Platform(detail) = platform_error(OPEN_OPERATION, error) else {
            panic!("expected a driver platform error");
        };
        assert!(detail.starts_with(OPEN_OPERATION));
        assert!(detail.contains("os error 5"));
    }
}
