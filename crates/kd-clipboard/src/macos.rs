use crate::{
    Clipboard, ClipboardContent, ClipboardSnapshot, Error, FileContentProvider, FileDescriptor,
    LocalFiles, Result, files, formats,
    worker::{Backend, Handle, Worker},
};
use objc2::{
    AnyThread, DefinedClass, define_class, msg_send,
    rc::{Retained, autoreleasepool},
    runtime::ProtocolObject,
};
use objc2_app_kit::{
    NSPasteboard, NSPasteboardItem, NSPasteboardItemDataProvider, NSPasteboardType,
    NSPasteboardWriting,
};
use objc2_foundation::{
    NSArray, NSData, NSDate, NSObject, NSObjectProtocol, NSRunLoop, NSString, NSURL,
};
use std::{
    path::PathBuf,
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, Instant},
};

const TEXT: &str = "public.utf8-plain-text";
const HTML: &str = "public.html";
const PNG: &str = "public.png";
const TIFF: &str = "public.tiff";
const FILE_URL: &str = "public.file-url";

pub(crate) mod app_files;

struct Deferred {
    entries: Vec<FileDescriptor>,
    provider: Arc<dyn FileContentProvider>,
    cache: Mutex<Option<std::result::Result<tempfile::TempDir, String>>>,
}

impl Deferred {
    fn root_url(&self, root: &str) -> Result<Retained<NSString>> {
        let mut cache = self
            .cache
            .lock()
            .map_err(|_| Error::Platform("file cache poisoned".into()))?;
        if cache.is_none() {
            let entries = self.entries.clone();
            let provider = self.provider.clone();
            // Native callbacks are synchronous. Bridge to a blocking thread so
            // async providers can safely enter their own runtime there.
            let result = thread::Builder::new()
                .name("clipboard-files".into())
                .spawn(move || -> Result<_> {
                    let directory = tempfile::Builder::new()
                        .prefix("clipboard-files-")
                        .tempdir()?;
                    files::materialize(&entries, &provider, directory.path())?;
                    Ok(directory)
                })?
                .join()
                .map_err(|_| Error::Platform("file provider panicked".into()))?
                .map_err(|e| e.to_string());
            *cache = Some(result);
        }
        let directory = match cache.as_ref() {
            Some(Ok(directory)) => directory,
            Some(Err(error)) => return Err(Error::Platform(error.clone())),
            None => return Err(Error::Platform("file cache unavailable".into())),
        };
        let path = directory.path().join(root);
        let path = path
            .to_str()
            .ok_or_else(|| Error::Invalid("temporary path must be UTF-8".into()))?;
        NSURL::fileURLWithPath(&NSString::from_str(path))
            .absoluteString()
            .ok_or_else(|| Error::Platform("cannot encode file URL".into()))
    }
}

struct ProviderState {
    deferred: Arc<Deferred>,
    root: String,
}
define_class!(
    // SAFETY: NSObject is the superclass; all ivars are owned Rust values. This
    // callbacks can arrive on the application's main run loop. Ivars are
    // immutable and the shared download cache uses a mutex.
    #[unsafe(super(NSObject))]
    #[name = "KDClipboardFileDataProvider"]
    #[ivars = ProviderState]
    struct DataProvider;
    // SAFETY: NSObject supplies the NSObjectProtocol requirements.
    unsafe impl NSObjectProtocol for DataProvider {}
    // SAFETY: The method implements the declared pasteboard provider selector.
    unsafe impl NSPasteboardItemDataProvider for DataProvider {
        #[unsafe(method(pasteboard:item:provideDataForType:))]
        fn provide(
            &self,
            _pasteboard: Option<&NSPasteboard>,
            item: &NSPasteboardItem,
            kind: &NSPasteboardType,
        ) {
            match self.ivars().deferred.root_url(&self.ivars().root) {
                Ok(url) => {
                    item.setString_forType(&url, kind);
                }
                Err(error) => {
                    tracing::warn!(%error, "cannot supply clipboard file URL");
                }
            }
        }
    }
);

impl DataProvider {
    fn new(deferred: Arc<Deferred>, root: String) -> Retained<Self> {
        let this = Self::alloc().set_ivars(ProviderState { deferred, root });
        // SAFETY: The allocated NSObject subclass has initialized ivars.
        unsafe { msg_send![super(this), init] }
    }
}

struct MacClipboard {
    pasteboard: Retained<NSPasteboard>,
    providers: Vec<Retained<DataProvider>>,
    // Keep completed URLs valid for applications using them after another copy.
    leases: Vec<Arc<Deferred>>,
    current: Option<(u64, Arc<Deferred>)>,
}

fn check(ok: bool) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(Error::Platform("pasteboard rejected data".into()))
    }
}

impl MacClipboard {
    fn publish(&mut self, items: &[Retained<NSPasteboardItem>]) -> Result<()> {
        let objects: Vec<&ProtocolObject<dyn NSPasteboardWriting>> = items
            .iter()
            .map(|item| ProtocolObject::from_ref(&**item))
            .collect();
        let array = NSArray::from_slice(&objects);
        self.pasteboard.clearContents();
        check(self.pasteboard.writeObjects(&array))
    }
    fn string(&self, kind: &str) -> Option<String> {
        self.pasteboard
            .stringForType(&NSString::from_str(kind))
            .map(|s| s.to_string())
    }
}

impl Backend for MacClipboard {
    fn sequence(&self) -> u64 {
        self.pasteboard.changeCount() as u64
    }
    fn read(&mut self) -> Result<ClipboardSnapshot> {
        let sequence = self.sequence();
        if app_files::is_temporary(sequence) {
            return Ok(ClipboardSnapshot {
                sequence,
                contents: Vec::new(),
                file_provider: None,
            });
        }
        let mut contents = Vec::new();
        if let Some(data) = self.pasteboard.dataForType(&NSString::from_str(PNG)) {
            let bytes = data.to_vec();
            formats::validate_png(&bytes)?;
            contents.push(ClipboardContent::Image(bytes));
        } else if let Some(data) = self.pasteboard.dataForType(&NSString::from_str(TIFF)) {
            contents.push(ClipboardContent::Image(formats::tiff_to_png(
                &data.to_vec(),
            )?));
        }
        let mut file_provider: Option<Arc<dyn FileContentProvider>> = None;
        if let Some((generation, deferred)) = &self.current
            && *generation == sequence
        {
            contents.push(ClipboardContent::Files(deferred.entries.clone()));
            file_provider = Some(deferred.provider.clone());
        }
        if contents.is_empty() {
            let mut paths = Vec::new();
            if let Some(items) = self.pasteboard.pasteboardItems() {
                for index in 0..items.count() {
                    let item = items.objectAtIndex(index);
                    if let Some(value) = item.stringForType(&NSString::from_str(FILE_URL)) {
                        let url = NSURL::URLWithString(&value)
                            .ok_or_else(|| Error::Invalid("malformed file URL".into()))?;
                        if !url.isFileURL()
                            || url.host().is_some_and(|host| {
                                !host.is_empty() && host.to_string() != "localhost"
                            })
                        {
                            return Err(Error::Invalid("clipboard file URL must be local".into()));
                        }
                        if let Some(path) = url.path() {
                            paths.push(PathBuf::from(path.to_string()));
                        }
                    }
                }
            }
            if !paths.is_empty() {
                let local = Arc::new(LocalFiles::from_paths(paths)?);
                contents.push(ClipboardContent::Files(local.descriptors().to_vec()));
                file_provider = Some(local);
            }
        }
        let text = self.string(TEXT);
        if let Some(html) = self.string(HTML) {
            contents.push(ClipboardContent::Html {
                html,
                alt_text: text.clone().unwrap_or_default(),
            });
        }
        if let Some(text) = text {
            contents.push(ClipboardContent::Text(text));
        }
        if sequence != self.sequence() {
            return Err(Error::Platform(
                "clipboard changed during read; retry".into(),
            ));
        }
        Ok(ClipboardSnapshot {
            sequence,
            contents,
            file_provider,
        })
    }
    fn write(&mut self, content: ClipboardContent) -> Result<()> {
        let item = NSPasteboardItem::new();
        match content {
            ClipboardContent::Text(text) => check(
                item.setString_forType(&NSString::from_str(&text), &NSString::from_str(TEXT)),
            )?,
            ClipboardContent::Html { html, alt_text } => {
                check(
                    item.setString_forType(&NSString::from_str(&html), &NSString::from_str(HTML)),
                )?;
                check(
                    item.setString_forType(
                        &NSString::from_str(&alt_text),
                        &NSString::from_str(TEXT),
                    ),
                )?;
            }
            ClipboardContent::Image(bytes) => {
                check(item.setData_forType(&NSData::with_bytes(&bytes), &NSString::from_str(PNG)))?
            }
            ClipboardContent::Files(_) => {
                return Err(Error::Invalid("use write_files_deferred for files".into()));
            }
        }
        self.publish(&[item])?;
        self.current = None;
        self.providers.clear();
        Ok(())
    }
    fn files(
        &mut self,
        entries: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()> {
        let deferred = Arc::new(Deferred {
            entries,
            provider,
            cache: Mutex::new(None),
        });
        let mut providers = Vec::new();
        let mut items = Vec::new();
        for entry in &deferred.entries {
            if entry.path.contains('/') {
                continue;
            }
            let data_provider = DataProvider::new(deferred.clone(), entry.path.clone());
            let item = NSPasteboardItem::new();
            check(item.setDataProvider_forTypes(
                ProtocolObject::from_ref(&*data_provider),
                &NSArray::from_slice(&[&*NSString::from_str(FILE_URL)]),
            ))?;
            providers.push(data_provider);
            items.push(item);
        }
        self.publish(&items)?;
        self.providers = providers;
        self.current = Some((self.sequence(), deferred.clone()));
        self.leases.push(deferred);
        Ok(())
    }
}

pub(crate) fn start() -> Result<Box<dyn Clipboard>> {
    let (tx, rx) = mpsc::channel();
    let (ready_tx, ready_rx) = mpsc::channel();
    let join = thread::Builder::new()
        .name("clipboard-macos".into())
        .spawn(move || {
            autoreleasepool(|_| {
                let pasteboard = NSPasteboard::generalPasteboard();
                let mut worker = Worker::new(MacClipboard {
                    pasteboard,
                    providers: Vec::new(),
                    leases: Vec::new(),
                    current: None,
                });
                let _ = ready_tx.send(());
                let mut poll = Instant::now();
                loop {
                    let keep_running = autoreleasepool(|_| {
                        if !worker.drain(&rx) {
                            return false;
                        }
                        if poll.elapsed() >= Duration::from_millis(250) {
                            worker.changed();
                            poll = Instant::now();
                        }
                        NSRunLoop::currentRunLoop()
                            .runUntilDate(&NSDate::dateWithTimeIntervalSinceNow(0.01));
                        true
                    });
                    if !keep_running {
                        break;
                    }
                    // NSRunLoop returns immediately when it has no sources.
                    thread::sleep(Duration::from_millis(10));
                }
                if worker
                    .backend
                    .current
                    .as_ref()
                    .is_some_and(|(generation, _)| *generation == worker.backend.sequence())
                {
                    crate::worker::writing(|| {
                        ((), worker.backend.pasteboard.clearContents() as u64)
                    });
                }
            });
        })?;
    ready_rx.recv().map_err(|_| Error::Stopped)?;
    Ok(Box::new(Handle {
        tx,
        join: Some(join),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::Cursor,
        sync::atomic::{AtomicUsize, Ordering},
    };
    struct Truncated(Arc<AtomicUsize>);
    impl FileContentProvider for Truncated {
        fn open(&self, _: usize) -> std::io::Result<Box<dyn std::io::Read + Send>> {
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(Cursor::new(b"short".to_vec())))
        }
    }
    #[test]
    fn failed_transfer_never_exposes_a_file_url() {
        let opens = Arc::new(AtomicUsize::new(0));
        let deferred = Deferred {
            entries: vec![FileDescriptor {
                path: "完整文件.txt".into(),
                size: 10,
                modified_unix_ms: None,
                is_directory: false,
            }],
            provider: Arc::new(Truncated(opens.clone())),
            cache: Mutex::new(None),
        };
        assert!(deferred.root_url("完整文件.txt").is_err());
        assert!(deferred.root_url("完整文件.txt").is_err());
        assert_eq!(
            opens.load(Ordering::SeqCst),
            1,
            "failed data must not be advertised or repeatedly downloaded"
        );
        assert!(matches!(*deferred.cache.lock().unwrap(), Some(Err(_))));
    }
}
