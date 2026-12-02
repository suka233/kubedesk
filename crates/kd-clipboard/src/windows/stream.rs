use crate::{FileContentProvider, spool::Spool};
use std::{
    ffi::c_void,
    mem,
    sync::{Arc, Mutex},
};
use windows::Win32::{
    Foundation::{
        E_FAIL, E_NOTIMPL, E_POINTER, S_FALSE, S_OK, STG_E_ACCESSDENIED, STG_E_INVALIDFUNCTION,
        STG_E_READFAULT, STG_E_WRITEFAULT,
    },
    System::Com::*,
};
use windows::core::{HRESULT, Ref, implement};

#[implement(IStream)]
pub(super) struct FileStream {
    spool: Arc<Mutex<Spool>>,
    position: Mutex<u64>,
    size: u64,
}
impl FileStream {
    pub fn create(provider: Arc<dyn FileContentProvider>, index: usize, size: u64) -> IStream {
        Self {
            spool: Arc::new(Mutex::new(Spool::new(provider, index, size))),
            position: Mutex::new(0),
            size,
        }
        .into()
    }
}

impl ISequentialStream_Impl for FileStream_Impl {
    fn Read(&self, pv: *mut c_void, cb: u32, read: *mut u32) -> HRESULT {
        // SAFETY: COM callers provide writable out pointers and a cb-byte buffer.
        unsafe {
            if !read.is_null() {
                read.write(0);
            }
            if cb == 0 {
                return S_OK;
            }
            if pv.is_null() {
                return E_POINTER;
            }
            let Ok(mut position) = self.position.lock() else {
                return E_FAIL;
            };
            let Ok(mut spool) = self.spool.lock() else {
                return E_FAIL;
            };
            let buffer = std::slice::from_raw_parts_mut(pv.cast::<u8>(), cb as usize);
            match spool.read_at(*position, buffer) {
                Ok(count) => {
                    *position += count as u64;
                    if !read.is_null() {
                        read.write(count as u32);
                    }
                    if count == cb as usize { S_OK } else { S_FALSE }
                }
                Err(_) => STG_E_READFAULT,
            }
        }
    }
    fn Write(&self, _: *const c_void, _: u32, written: *mut u32) -> HRESULT {
        // SAFETY: The optional COM out pointer is writable when non-null.
        unsafe {
            if !written.is_null() {
                written.write(0);
            }
        }
        STG_E_ACCESSDENIED
    }
}

impl IStream_Impl for FileStream_Impl {
    fn Seek(
        &self,
        movement: i64,
        origin: STREAM_SEEK,
        new_position: *mut u64,
    ) -> windows::core::Result<()> {
        let mut position = self
            .position
            .lock()
            .map_err(|_| windows::core::Error::from_hresult(E_FAIL))?;
        let base = match origin {
            STREAM_SEEK_SET => 0,
            STREAM_SEEK_CUR => *position,
            STREAM_SEEK_END => self.size,
            _ => return Err(STG_E_INVALIDFUNCTION.into()),
        };
        let next = i128::from(base) + i128::from(movement);
        *position = u64::try_from(next)
            .map_err(|_| windows::core::Error::from_hresult(STG_E_INVALIDFUNCTION))?;
        // SAFETY: The optional COM out pointer is writable when non-null.
        unsafe {
            if !new_position.is_null() {
                new_position.write(*position);
            }
        }
        Ok(())
    }
    fn SetSize(&self, _: u64) -> windows::core::Result<()> {
        Err(STG_E_ACCESSDENIED.into())
    }
    fn CopyTo(
        &self,
        target: Ref<IStream>,
        mut bytes: u64,
        read: *mut u64,
        written: *mut u64,
    ) -> windows::core::Result<()> {
        let target = target
            .as_ref()
            .ok_or_else(|| windows::core::Error::from_hresult(E_POINTER))?;
        let mut total_read = 0;
        let mut total_written = 0;
        // SAFETY: Optional out pointers belong to the COM caller. The local
        // buffers passed to Read and Write live throughout each synchronous call.
        unsafe {
            if !read.is_null() {
                read.write(0);
            }
            if !written.is_null() {
                written.write(0);
            }
            let mut buffer = [0u8; 64 * 1024];
            while bytes > 0 {
                let count = bytes.min(buffer.len() as u64) as u32;
                let mut got = 0;
                self.Read(buffer.as_mut_ptr().cast(), count, &mut got)
                    .ok()?;
                if got == 0 {
                    break;
                }
                total_read += u64::from(got);
                if !read.is_null() {
                    read.write(total_read);
                }
                let mut put = 0;
                target
                    .Write(buffer.as_ptr().cast(), got, Some(&mut put))
                    .ok()?;
                total_written += u64::from(put);
                if !written.is_null() {
                    written.write(total_written);
                }
                if put != got {
                    return Err(STG_E_WRITEFAULT.into());
                }
                bytes -= u64::from(got);
            }
        }
        Ok(())
    }
    fn Commit(&self, _: &STGC) -> windows::core::Result<()> {
        Ok(())
    }
    fn Revert(&self) -> windows::core::Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn LockRegion(&self, _: u64, _: u64, _: &LOCKTYPE) -> windows::core::Result<()> {
        Err(STG_E_INVALIDFUNCTION.into())
    }
    fn UnlockRegion(&self, _: u64, _: u64, _: u32) -> windows::core::Result<()> {
        Err(STG_E_INVALIDFUNCTION.into())
    }
    fn Stat(&self, stat: *mut STATSTG, _: &STATFLAG) -> windows::core::Result<()> {
        if stat.is_null() {
            return Err(E_POINTER.into());
        }
        // SAFETY: COM supplies storage for STATSTG. A null name is valid with
        // STATFLAG_NONAME and avoids allocating an unnecessary display name.
        unsafe {
            stat.write(STATSTG {
                r#type: STGTY_STREAM.0 as u32,
                cbSize: self.size,
                grfMode: STGM_READ,
                ..mem::zeroed()
            });
        }
        Ok(())
    }
    fn Clone(&self) -> windows::core::Result<IStream> {
        let position = *self
            .position
            .lock()
            .map_err(|_| windows::core::Error::from_hresult(E_FAIL))?;
        Ok(FileStream {
            spool: self.spool.clone(),
            position: Mutex::new(position),
            size: self.size,
        }
        .into())
    }
}
