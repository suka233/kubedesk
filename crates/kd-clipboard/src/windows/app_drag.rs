use std::{
    fs::File,
    io::{self, Read},
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
};

use windows::{
    Win32::System::SystemServices::{MK_LBUTTON, MODIFIERKEYS_FLAGS},
    core::{BOOL, HRESULT, implement},
};

use super::*;

type Stage = Box<dyn FnOnce() -> io::Result<tempfile::TempDir> + Send>;

struct StagedFiles {
    directory: OnceLock<tempfile::TempDir>,
    entries: Vec<FileDescriptor>,
}

impl FileContentProvider for StagedFiles {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let directory = self
            .directory
            .get()
            .ok_or_else(|| io::Error::other("drag was not dropped"))?;
        Ok(Box::new(File::open(
            directory.path().join(&self.entries[index].path),
        )?))
    }
}

#[implement(IDropSource)]
struct FileDropSource {
    target_accepts: AtomicBool,
    ready: Arc<AtomicBool>,
    stage: Mutex<Option<Stage>>,
    staged: Arc<StagedFiles>,
}

impl IDropSource_Impl for FileDropSource_Impl {
    fn QueryContinueDrag(&self, escape: BOOL, keys: MODIFIERKEYS_FLAGS) -> HRESULT {
        if escape.as_bool() {
            return DRAGDROP_S_CANCEL;
        }
        if keys.contains(MK_LBUTTON) {
            return S_OK;
        }
        if !self.target_accepts.load(Ordering::Acquire) {
            return DRAGDROP_S_CANCEL;
        }
        // Explorer has the metadata at this point. Complete the transfer before
        // calling the drop target so it cannot create a file for a failed download.
        let stage = self.stage.lock().expect("drag stage").take();
        match stage.map(|stage| stage()) {
            Some(Ok(directory)) => {
                let _ = self.staged.directory.set(directory);
                self.ready.store(true, Ordering::Release);
                DRAGDROP_S_DROP
            }
            Some(Err(error)) => {
                tracing::info!(
                    event = "app_file_drag_stage",
                    status = "failed",
                    error_kind = ?error.kind(),
                    error_code = ?error.raw_os_error(),
                );
                DRAGDROP_S_CANCEL
            }
            None if self.ready.load(Ordering::Acquire) => DRAGDROP_S_DROP,
            None => DRAGDROP_S_CANCEL,
        }
    }

    fn GiveFeedback(&self, effect: DROPEFFECT) -> HRESULT {
        self.target_accepts
            .store(effect.contains(DROPEFFECT_COPY), Ordering::Release);
        DRAGDROP_S_USEDEFAULTCURSORS
    }
}

/// Runs a copy drag on the caller's OLE-initialized UI thread. The stage closure is
/// called only when the user releases over a destination that accepts the selection.
pub fn start_file_drag(
    entries: Vec<FileDescriptor>,
    stage: impl FnOnce() -> io::Result<tempfile::TempDir> + Send + 'static,
) -> Result<bool> {
    let count = entries.len();
    let descriptors = formats::file_group_descriptor(&entries)?;
    let ready = Arc::new(AtomicBool::new(false));
    let staged = Arc::new(StagedFiles {
        directory: OnceLock::new(),
        entries: entries.clone(),
    });
    let data: IDataObject = DataObject {
        formats: vec![(registered(w!("FileGroupDescriptorW"))?, descriptors)],
        files: Some(DeferredFiles {
            entries,
            provider: staged.clone(),
            contents_format: registered(w!("FileContents"))?,
            ready: Some(ready.clone()),
        }),
    }
    .into();
    let source: IDropSource = FileDropSource {
        target_accepts: AtomicBool::new(false),
        stage: Mutex::new(Some(Box::new(stage))),
        ready,
        staged,
    }
    .into();
    let mut effect = DROPEFFECT_NONE;
    tracing::info!(event = "app_file_drag_ole", status = "starting", count);
    // SAFETY: The creating UI thread owns and keeps both interfaces alive for the OLE loop.
    let result = unsafe { DoDragDrop(&data, &source, DROPEFFECT_COPY, &mut effect) };
    tracing::info!(
        event = "app_file_drag_ole",
        status = "finished",
        count,
        hresult = result.0,
        effect = effect.0,
    );
    result.ok().map_err(native)?;
    Ok(result == DRAGDROP_S_DROP && effect.contains(DROPEFFECT_COPY))
}
