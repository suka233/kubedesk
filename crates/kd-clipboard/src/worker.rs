use crate::{
    Clipboard, ClipboardContent, ClipboardEvent, ClipboardEvents, ClipboardSnapshot, Error,
    FileContentProvider, FileDescriptor, Result, files,
};
use std::sync::{
    Arc, Mutex,
    mpsc::{self, Receiver, Sender, SyncSender},
};

// Serialize writes made by different handles so they do not echo back into one
// another's watchers. Native reads and generation observation share this lock.
static OWN_SEQUENCE: Mutex<Option<u64>> = Mutex::new(None);

pub(crate) fn writing<T>(write: impl FnOnce() -> (T, u64)) -> T {
    writing_if(|| {
        let (result, sequence) = write();
        (result, Some(sequence))
    })
}

pub(crate) fn writing_if<T>(write: impl FnOnce() -> (T, Option<u64>)) -> T {
    let mut own = OWN_SEQUENCE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let (result, sequence) = write();
    if let Some(sequence) = sequence {
        *own = Some(sequence);
    }
    result
}

#[cfg(target_os = "macos")]
pub(crate) fn after_write<T>(read: impl FnOnce() -> T) -> T {
    let _own = OWN_SEQUENCE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    read()
}

pub(crate) enum Request {
    Shutdown,
    Read(Sender<Result<ClipboardSnapshot>>),
    Write(ClipboardContent, Sender<Result<()>>),
    Files(
        Vec<FileDescriptor>,
        Arc<dyn FileContentProvider>,
        Sender<Result<()>>,
    ),
    Watch(SyncSender<ClipboardEvent>, Sender<Result<()>>),
}

pub(crate) struct Handle {
    pub tx: Sender<Request>,
    pub join: Option<std::thread::JoinHandle<()>>,
}
impl Drop for Handle {
    fn drop(&mut self) {
        let _ = self.tx.send(Request::Shutdown);
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}
impl Handle {
    fn call<T>(&self, request: impl FnOnce(Sender<Result<T>>) -> Request) -> Result<T> {
        let (tx, rx) = mpsc::channel();
        self.tx.send(request(tx)).map_err(|_| Error::Stopped)?;
        rx.recv().map_err(|_| Error::Stopped)?
    }
}

impl Clipboard for Handle {
    fn read(&self) -> Result<ClipboardSnapshot> {
        self.call(Request::Read)
    }
    fn write_text(&self, text: &str) -> Result<()> {
        self.call(|tx| Request::Write(ClipboardContent::Text(text.into()), tx))
    }
    fn write_html(&self, html: &str, alt_text: &str) -> Result<()> {
        self.call(|tx| {
            Request::Write(
                ClipboardContent::Html {
                    html: html.into(),
                    alt_text: alt_text.into(),
                },
                tx,
            )
        })
    }
    fn write_image(&self, png: &[u8]) -> Result<()> {
        crate::formats::validate_png(png)?;
        self.call(|tx| Request::Write(ClipboardContent::Image(png.into()), tx))
    }
    fn write_files_deferred(
        &self,
        descriptors: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()> {
        files::validate(&descriptors)?;
        self.call(|tx| Request::Files(descriptors, provider, tx))
    }
    fn watch(&self) -> Result<ClipboardEvents> {
        let (tx, rx) = mpsc::sync_channel(1);
        self.call(|reply| Request::Watch(tx, reply))?;
        Ok(rx)
    }
}

pub(crate) trait Backend {
    fn owns_change(&self) -> bool {
        false
    }
    fn sequence(&self) -> u64;
    fn read(&mut self) -> Result<ClipboardSnapshot>;
    fn write(&mut self, content: ClipboardContent) -> Result<()>;
    fn files(
        &mut self,
        descriptors: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()>;
}

pub(crate) struct Worker<B> {
    pub backend: B,
    seen: u64,
    watchers: Vec<SyncSender<ClipboardEvent>>,
}
impl<B: Backend> Worker<B> {
    pub fn new(backend: B) -> Self {
        Self {
            seen: backend.sequence(),
            backend,
            watchers: Vec::new(),
        }
    }
    pub fn changed(&mut self) {
        let own = OWN_SEQUENCE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let sequence = self.backend.sequence();
        if self.seen != sequence {
            self.seen = sequence;
            if *own == Some(sequence) || self.backend.owns_change() {
                return;
            }
            self.watchers.retain(|tx| {
                !matches!(
                    tx.try_send(ClipboardEvent { sequence }),
                    Err(mpsc::TrySendError::Disconnected(_))
                )
            });
        }
    }
    pub fn handle(&mut self, request: Request) {
        // Observe an external change even if a write request arrives before a poll.
        self.changed();
        match request {
            Request::Shutdown => {}
            Request::Read(tx) => {
                let _ = tx.send(self.backend.read());
            }
            Request::Write(content, tx) => {
                let result = writing(|| {
                    let result = self.backend.write(content);
                    self.seen = self.backend.sequence();
                    (result, self.seen)
                });
                let _ = tx.send(result);
            }
            Request::Files(entries, provider, tx) => {
                let result = writing(|| {
                    let result = self.backend.files(entries, provider);
                    self.seen = self.backend.sequence();
                    (result, self.seen)
                });
                let _ = tx.send(result);
            }
            Request::Watch(watcher, tx) => {
                self.watchers.push(watcher);
                let _ = tx.send(Ok(()));
            }
        }
    }
    pub fn drain(&mut self, rx: &Receiver<Request>) -> bool {
        loop {
            match rx.try_recv() {
                Ok(Request::Shutdown) => return false,
                Ok(request) => self.handle(request),
                Err(mpsc::TryRecvError::Empty) => return true,
                Err(mpsc::TryRecvError::Disconnected) => return false,
            }
        }
    }
}
