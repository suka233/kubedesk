use super::stream::FileStream;
use crate::{FileContentProvider, FileDescriptor};
use std::{
    mem::ManuallyDrop,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};
use windows::Win32::{
    Foundation::*,
    System::{Com::*, Memory::*},
    UI::Shell::SHCreateStdEnumFmtEtc,
};
use windows::core::{BOOL, HRESULT, Ref, implement};

const E_PENDING: HRESULT = HRESULT(0x8000_000a_u32 as i32);

pub(super) struct DeferredFiles {
    pub entries: Vec<FileDescriptor>,
    pub provider: Arc<dyn FileContentProvider>,
    pub contents_format: u16,
    pub ready: Option<Arc<AtomicBool>>,
}

#[implement(IDataObject)]
pub(super) struct DataObject {
    pub formats: Vec<(u16, Vec<u8>)>,
    pub files: Option<DeferredFiles>,
}

fn format(id: u16, index: i32, medium: TYMED) -> FORMATETC {
    FORMATETC {
        cfFormat: id,
        dwAspect: DVASPECT_CONTENT.0,
        lindex: index,
        tymed: medium.0 as u32,
        ..Default::default()
    }
}

pub(super) fn global(bytes: &[u8]) -> windows::core::Result<STGMEDIUM> {
    // SAFETY: Movable global memory is locked for copying and transferred to the
    // receiving COM caller, which releases it using ReleaseStgMedium.
    unsafe {
        let memory = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1))?;
        let pointer = GlobalLock(memory);
        if pointer.is_null() {
            let _ = GlobalFree(Some(memory));
            return Err(windows::core::Error::from_thread());
        }
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), pointer.cast::<u8>(), bytes.len());
        let _ = GlobalUnlock(memory);
        Ok(STGMEDIUM {
            tymed: TYMED_HGLOBAL.0 as u32,
            u: STGMEDIUM_0 { hGlobal: memory },
            pUnkForRelease: ManuallyDrop::new(None),
        })
    }
}

impl DataObject_Impl {
    fn query(&self, requested: *const FORMATETC) -> HRESULT {
        // SAFETY: COM supplies a FORMATETC pointer for the duration of this call.
        let Some(requested) = (unsafe { requested.as_ref() }) else {
            return E_POINTER;
        };
        if requested.dwAspect != DVASPECT_CONTENT.0 {
            return DV_E_DVASPECT;
        }
        if !requested.ptd.is_null() {
            return DV_E_DVTARGETDEVICE;
        }
        if self.formats.iter().any(|(id, _)| *id == requested.cfFormat) {
            if requested.lindex != -1 {
                return DV_E_LINDEX;
            }
            return if requested.tymed & TYMED_HGLOBAL.0 as u32 != 0 {
                S_OK
            } else {
                DV_E_TYMED
            };
        }
        if let Some(files) = &self.files
            && requested.cfFormat == files.contents_format
        {
            if requested.lindex < 0
                || files
                    .entries
                    .get(requested.lindex as usize)
                    .is_none_or(|entry| entry.is_directory)
            {
                return DV_E_LINDEX;
            }
            return if requested.tymed & TYMED_ISTREAM.0 as u32 != 0 {
                S_OK
            } else {
                DV_E_TYMED
            };
        }
        DV_E_FORMATETC
    }
}

impl IDataObject_Impl for DataObject_Impl {
    fn GetData(&self, requested: *const FORMATETC) -> windows::core::Result<STGMEDIUM> {
        self.query(requested).ok()?;
        // SAFETY: query checked the pointer and required FORMATETC fields.
        let requested = unsafe { &*requested };
        if let Some((_, bytes)) = self
            .formats
            .iter()
            .find(|(id, _)| *id == requested.cfFormat)
        {
            return global(bytes);
        }
        let files = self
            .files
            .as_ref()
            .ok_or_else(|| windows::core::Error::from_hresult(DV_E_FORMATETC))?;
        if files
            .ready
            .as_ref()
            .is_some_and(|ready| !ready.load(Ordering::Acquire))
        {
            return Err(E_PENDING.into());
        }
        let index = requested.lindex as usize;
        let stream = FileStream::create(files.provider.clone(), index, files.entries[index].size);
        Ok(STGMEDIUM {
            tymed: TYMED_ISTREAM.0 as u32,
            u: STGMEDIUM_0 {
                pstm: ManuallyDrop::new(Some(stream)),
            },
            pUnkForRelease: ManuallyDrop::new(None),
        })
    }
    fn GetDataHere(&self, _: *const FORMATETC, _: *mut STGMEDIUM) -> windows::core::Result<()> {
        Err(DV_E_TYMED.into())
    }
    fn QueryGetData(&self, requested: *const FORMATETC) -> HRESULT {
        self.query(requested)
    }
    fn GetCanonicalFormatEtc(&self, input: *const FORMATETC, output: *mut FORMATETC) -> HRESULT {
        if input.is_null() || output.is_null() {
            return E_POINTER;
        }
        // SAFETY: Both COM pointers are valid for one FORMATETC; no target device
        // allocation is returned, as required for DATA_S_SAMEFORMATETC.
        unsafe {
            output.write(*input);
            (*output).ptd = std::ptr::null_mut();
        }
        DATA_S_SAMEFORMATETC
    }
    fn SetData(
        &self,
        _: *const FORMATETC,
        _: *const STGMEDIUM,
        _: BOOL,
    ) -> windows::core::Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn EnumFormatEtc(&self, direction: u32) -> windows::core::Result<IEnumFORMATETC> {
        if direction != DATADIR_GET.0 as u32 {
            return Err(E_NOTIMPL.into());
        }
        let mut formats: Vec<_> = self
            .formats
            .iter()
            .map(|(id, _)| format(*id, -1, TYMED_HGLOBAL))
            .collect();
        if let Some(files) = &self.files {
            for (index, entry) in files.entries.iter().enumerate() {
                if !entry.is_directory {
                    formats.push(format(files.contents_format, index as i32, TYMED_ISTREAM));
                }
            }
        }
        // SAFETY: The shell copies this initialized array into its enumerator.
        unsafe { SHCreateStdEnumFmtEtc(&formats) }
    }
    fn DAdvise(
        &self,
        _: *const FORMATETC,
        _: u32,
        _: Ref<IAdviseSink>,
    ) -> windows::core::Result<u32> {
        Err(OLE_E_ADVISENOTSUPPORTED.into())
    }
    fn DUnadvise(&self, _: u32) -> windows::core::Result<()> {
        Err(OLE_E_ADVISENOTSUPPORTED.into())
    }
    fn EnumDAdvise(&self) -> windows::core::Result<IEnumSTATDATA> {
        Err(OLE_E_ADVISENOTSUPPORTED.into())
    }
}
