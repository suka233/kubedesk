pub(crate) mod app_drag;
mod data_object;
mod stream;

use crate::{
    Clipboard, ClipboardContent, ClipboardSnapshot, Error, FileContentProvider, FileDescriptor,
    LocalFiles, Result, formats,
    worker::{Backend, Handle, Worker},
};
use data_object::{DataObject, DeferredFiles};
use std::{
    path::PathBuf,
    sync::{Arc, mpsc},
    thread,
    time::Duration,
};
use windows::{
    Win32::{
        Foundation::*,
        System::{
            Com::IDataObject, DataExchange::*, LibraryLoader::GetModuleHandleW, Memory::*, Ole::*,
        },
        UI::{
            Shell::{DragQueryFileW, HDROP},
            WindowsAndMessaging::*,
        },
    },
    core::{Interface, PCWSTR, w},
};

// Preserve S_FALSE, which the generated Result<()> wrapper intentionally erases.
#[link(name = "ole32")]
unsafe extern "system" {
    #[link_name = "OleIsCurrentClipboard"]
    fn is_current_clipboard(object: *mut std::ffi::c_void) -> windows::core::HRESULT;
}

fn native(error: windows::core::Error) -> Error {
    Error::Platform(error.to_string())
}
fn registered(name: PCWSTR) -> Result<u16> {
    // SAFETY: All names passed here are static, NUL-terminated UTF-16 strings.
    let id = unsafe { RegisterClipboardFormatW(name) };
    if id == 0 {
        return Err(native(windows::core::Error::from_thread()));
    }
    Ok(id as u16)
}

struct WinClipboard {
    window: HWND,
    html: u16,
    png: u16,
    descriptor: u16,
    contents: u16,
    owned: Option<IDataObject>,
    deferred: Option<(Vec<FileDescriptor>, Arc<dyn FileContentProvider>)>,
}

impl WinClipboard {
    fn new() -> Result<Self> {
        // SAFETY: This runs on a new dedicated STA thread. The hidden message
        // window lives on that thread and its class has no application state.
        unsafe {
            let instance = HINSTANCE(GetModuleHandleW(None).map_err(native)?.0);
            let class = w!("KDClipboardMessageWindow");
            let definition = WNDCLASSW {
                lpfnWndProc: Some(window_proc),
                hInstance: instance,
                lpszClassName: class,
                ..Default::default()
            };
            let _ = RegisterClassW(&definition);
            let window = CreateWindowExW(
                WINDOW_EX_STYLE::default(),
                class,
                w!(""),
                WINDOW_STYLE::default(),
                0,
                0,
                0,
                0,
                Some(HWND_MESSAGE),
                None,
                Some(instance),
                None,
            )
            .map_err(native)?;
            let mut clipboard = Self {
                window,
                html: 0,
                png: 0,
                descriptor: 0,
                contents: 0,
                owned: None,
                deferred: None,
            };
            AddClipboardFormatListener(window).map_err(native)?;
            clipboard.html = registered(w!("HTML Format"))?;
            clipboard.png = registered(w!("PNG"))?;
            clipboard.descriptor = registered(w!("FileGroupDescriptorW"))?;
            clipboard.contents = registered(w!("FileContents"))?;
            Ok(clipboard)
        }
    }
    fn publish(&mut self, object: DataObject) -> Result<()> {
        let object: IDataObject = object.into();
        // SAFETY: The data object and its COM references stay on the STA thread.
        unsafe {
            OleSetClipboard(&object).map_err(native)?;
        }
        self.owned = Some(object);
        Ok(())
    }
}

impl Drop for WinClipboard {
    fn drop(&mut self) {
        // SAFETY: All cleanup happens on the creating STA before OleUninitialize.
        unsafe {
            if self.owns_change() {
                crate::worker::writing(|| {
                    if self.deferred.is_some() {
                        let _ = OleSetClipboard(None);
                    } else {
                        let _ = OleFlushClipboard();
                    }
                    ((), self.sequence())
                });
            }
            let _ = RemoveClipboardFormatListener(self.window);
            let _ = DestroyWindow(self.window);
        }
    }
}

struct Opened;
impl Opened {
    fn new(window: HWND) -> Result<Self> {
        // SAFETY: Open and Close run on one thread. A short retry handles the
        // clipboard being briefly held by another application's copy operation.
        for attempt in 0..5 {
            match unsafe { OpenClipboard(Some(window)) } {
                Ok(()) => return Ok(Self),
                Err(error) if attempt == 4 => return Err(native(error)),
                Err(_) => thread::sleep(Duration::from_millis(10)),
            }
        }
        Err(Error::Platform("cannot open clipboard".into()))
    }
}
impl Drop for Opened {
    fn drop(&mut self) {
        // SAFETY: This guard owns an open clipboard on the current thread.
        unsafe {
            let _ = CloseClipboard();
        }
    }
}

fn read_global(format: u16) -> Result<Option<Vec<u8>>> {
    // SAFETY: The caller holds the clipboard open. A locked HGLOBAL is copied
    // within its reported bounds and unlocked before returning.
    unsafe {
        if IsClipboardFormatAvailable(u32::from(format)).is_err() {
            return Ok(None);
        }
        let handle = GetClipboardData(u32::from(format)).map_err(native)?;
        let global = HGLOBAL(handle.0);
        let size = GlobalSize(global);
        if size == 0 || size > 256 * 1024 * 1024 {
            return Err(Error::Invalid(
                "clipboard allocation is empty or too large".into(),
            ));
        }
        let data = GlobalLock(global);
        if data.is_null() {
            return Err(native(windows::core::Error::from_thread()));
        }
        let bytes = std::slice::from_raw_parts(data.cast::<u8>(), size).to_vec();
        let _ = GlobalUnlock(global);
        Ok(Some(bytes))
    }
}

fn unicode(bytes: &[u8]) -> Result<String> {
    if !bytes.len().is_multiple_of(2) {
        return Err(Error::Invalid("unaligned Unicode clipboard data".into()));
    }
    let units: Vec<_> = bytes
        .chunks_exact(2)
        .map(|b| u16::from_le_bytes([b[0], b[1]]))
        .take_while(|&v| v != 0)
        .collect();
    String::from_utf16(&units).map_err(|_| Error::Invalid("invalid clipboard UTF-16".into()))
}

fn text_bytes(text: &str) -> Result<Vec<u8>> {
    if text.contains('\0') {
        return Err(Error::Invalid(
            "Windows clipboard text cannot contain NUL".into(),
        ));
    }
    Ok(text
        .encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect())
}

impl Backend for WinClipboard {
    fn sequence(&self) -> u64 {
        // SAFETY: This API has no input or ownership requirements.
        u64::from(unsafe { GetClipboardSequenceNumber() })
    }
    fn owns_change(&self) -> bool {
        // SAFETY: The interface is live and belongs to this STA. S_OK, and not
        // S_FALSE, means delayed rendering is still part of our own write.
        self.owned
            .as_ref()
            .is_some_and(|object| unsafe { is_current_clipboard(object.as_raw()) == S_OK })
    }
    fn read(&mut self) -> Result<ClipboardSnapshot> {
        let sequence = self.sequence();
        let _opened = Opened::new(self.window)?;
        let mut contents = Vec::new();
        if let Some(png) = read_global(self.png)? {
            formats::validate_png(&png)?;
            contents.push(ClipboardContent::Image(png));
        } else if let Some(dib) = read_global(CF_DIBV5.0)?.or(read_global(CF_DIB.0)?) {
            contents.push(ClipboardContent::Image(formats::dib_to_png(&dib)?));
        }
        let mut file_provider: Option<Arc<dyn FileContentProvider>> = None;
        if self.owns_change()
            && let Some((entries, provider)) = &self.deferred
        {
            contents.push(ClipboardContent::Files(entries.clone()));
            file_provider = Some(provider.clone());
        }
        // SAFETY: CF_HDROP is queried while the clipboard is open; DragQueryFileW
        // receives buffers sized using its length query, with an explicit cap.
        unsafe {
            if contents.is_empty() && IsClipboardFormatAvailable(u32::from(CF_HDROP.0)).is_ok() {
                let handle = HDROP(GetClipboardData(u32::from(CF_HDROP.0)).map_err(native)?.0);
                let count = DragQueryFileW(handle, u32::MAX, None);
                if count == 0 || count > 100_000 {
                    return Err(Error::Invalid("invalid file drop count".into()));
                }
                let mut paths = Vec::new();
                for index in 0..count {
                    let length = DragQueryFileW(handle, index, None) as usize;
                    if length == 0 || length > 32767 {
                        return Err(Error::Invalid("invalid file drop path".into()));
                    }
                    let mut buffer = vec![0u16; length + 1];
                    if DragQueryFileW(handle, index, Some(&mut buffer)) as usize != length {
                        return Err(Error::Invalid("file drop path changed".into()));
                    }
                    paths.push(PathBuf::from(
                        String::from_utf16(&buffer[..length])
                            .map_err(|_| Error::Invalid("invalid file drop UTF-16".into()))?,
                    ));
                }
                let local = Arc::new(LocalFiles::from_paths(paths)?);
                contents.push(ClipboardContent::Files(local.descriptors().to_vec()));
                file_provider = Some(local);
            }
        }
        let text = read_global(CF_UNICODETEXT.0)?
            .map(|bytes| unicode(&bytes))
            .transpose()?;
        if let Some(html) = read_global(self.html)? {
            contents.push(ClipboardContent::Html {
                html: formats::decode_html(&html)?,
                alt_text: text.clone().unwrap_or_default(),
            });
        }
        if let Some(text) = text {
            contents.push(ClipboardContent::Text(text));
        }
        if sequence != self.sequence() && !self.owns_change() {
            return Err(Error::Platform(
                "clipboard changed during read; retry".into(),
            ));
        }
        Ok(ClipboardSnapshot {
            sequence: self.sequence(),
            contents,
            file_provider,
        })
    }
    fn write(&mut self, content: ClipboardContent) -> Result<()> {
        let formats = match content {
            ClipboardContent::Text(text) => vec![(CF_UNICODETEXT.0, text_bytes(&text)?)],
            ClipboardContent::Html { html, alt_text } => vec![
                (self.html, formats::encode_html(&html)),
                (CF_UNICODETEXT.0, text_bytes(&alt_text)?),
            ],
            ClipboardContent::Image(png) => {
                let dib = formats::png_to_dib(&png)?;
                let legacy = formats::legacy_dib(&dib);
                vec![(CF_DIBV5.0, dib), (CF_DIB.0, legacy), (self.png, png)]
            }
            ClipboardContent::Files(_) => {
                return Err(Error::Invalid("use write_files_deferred for files".into()));
            }
        };
        self.publish(DataObject {
            formats,
            files: None,
        })?;
        self.deferred = None;
        Ok(())
    }
    fn write_from_peer(&mut self, content: ClipboardContent) -> Result<()> {
        self.write(content)?;
        // Rendering may otherwise change the sequence the next time a tab reads it.
        // SAFETY: The data object was just published on this STA thread.
        unsafe { OleFlushClipboard().map_err(native)? };
        self.owned = None;
        Ok(())
    }
    fn files(
        &mut self,
        entries: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()> {
        let descriptors = formats::file_group_descriptor(&entries)?;
        self.publish(DataObject {
            formats: vec![(self.descriptor, descriptors)],
            files: Some(DeferredFiles {
                entries: entries.clone(),
                provider: provider.clone(),
                contents_format: self.contents,
                ready: None,
            }),
        })?;
        self.deferred = Some((entries, provider));
        Ok(())
    }
}

// SAFETY: The window has no stored pointers and delegates all messages to the
// system. WM_CLIPBOARDUPDATE is observed by the owning thread's message pump.
unsafe extern "system" fn window_proc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    unsafe { DefWindowProcW(window, message, wparam, lparam) }
}

pub(crate) fn start() -> Result<Box<dyn Clipboard>> {
    let (tx, rx) = mpsc::channel();
    let (ready_tx, ready_rx) = mpsc::channel();
    let join = thread::Builder::new()
        .name("clipboard-sta".into())
        .spawn(move || {
            // SAFETY: This newly spawned OS thread has no previous COM apartment.
            if let Err(error) = unsafe { OleInitialize(None) } {
                let _ = ready_tx.send(Err(native(error)));
                return;
            }
            let result = WinClipboard::new();
            match result {
                Ok(backend) => {
                    let mut worker = Worker::new(backend);
                    let _ = ready_tx.send(Ok(()));
                    while worker.drain(&rx) {
                        let mut message = MSG::default();
                        // SAFETY: Messages and native COM calls are dispatched on
                        // the STA which created the message window and data object.
                        unsafe {
                            while PeekMessageW(&mut message, None, 0, 0, PM_REMOVE).as_bool() {
                                if message.message == WM_CLIPBOARDUPDATE {
                                    worker.changed();
                                }
                                let _ = TranslateMessage(&message);
                                DispatchMessageW(&message);
                            }
                        }
                        thread::sleep(Duration::from_millis(10));
                    }
                }
                Err(error) => {
                    let _ = ready_tx.send(Err(error));
                }
            }
            // SAFETY: All data objects and windows were dropped before uninitializing.
            unsafe {
                OleUninitialize();
            }
        })?;
    ready_rx.recv().map_err(|_| Error::Stopped)??;
    Ok(Box::new(Handle {
        tx,
        join: Some(join),
    }))
}
