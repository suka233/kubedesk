use crate::{
    Clipboard, ClipboardContent, ClipboardEvent, ClipboardEvents, ClipboardSnapshot,
    ClipboardSource, Error, FileContentProvider, FileDescriptor, Result, files,
};
use std::sync::{
    Arc, Mutex,
    mpsc::{self, Receiver, Sender, SyncSender},
};

// Serialize writes made by different handles so they do not echo back into one
// another's watchers. Native reads and generation observation share this lock.
struct OwnWrite {
    sequence: u64,
    source: Option<ClipboardSource>,
}

static OWN_WRITE: Mutex<Option<OwnWrite>> = Mutex::new(None);

fn peer_source(sequence: u64) -> Option<ClipboardSource> {
    OWN_WRITE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .as_ref()
        .filter(|write| write.sequence == sequence)
        .and_then(|write| write.source)
}

pub(crate) fn writing<T>(write: impl FnOnce() -> (T, u64)) -> T {
    writing_if(|| {
        let (result, sequence) = write();
        (result, Some(sequence))
    })
}

pub(crate) fn writing_if<T>(write: impl FnOnce() -> (T, Option<u64>)) -> T {
    record_write(None, write)
}

fn record_write<T>(source: Option<ClipboardSource>, write: impl FnOnce() -> (T, Option<u64>)) -> T {
    let mut own = OWN_WRITE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let (result, sequence) = write();
    if let Some(sequence) = sequence {
        *own = Some(OwnWrite { sequence, source });
    }
    result
}

#[cfg(target_os = "macos")]
pub(crate) fn after_write<T>(read: impl FnOnce() -> T) -> T {
    let _own = OWN_WRITE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    read()
}

pub(crate) enum Request {
    Shutdown,
    Read(Sender<Result<ClipboardSnapshot>>),
    ReadExternalChange(Sender<Result<Option<ClipboardSnapshot>>>),
    ReadFromOtherPeer(ClipboardSource, Sender<Result<Option<ClipboardSnapshot>>>),
    Write(
        ClipboardContent,
        Option<ClipboardSource>,
        Sender<Result<()>>,
    ),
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
    fn read_external_change(&self) -> Result<Option<ClipboardSnapshot>> {
        self.call(Request::ReadExternalChange)
    }
    fn write_text(&self, text: &str) -> Result<()> {
        self.call(|tx| Request::Write(ClipboardContent::Text(text.into()), None, tx))
    }
    fn write_html(&self, html: &str, alt_text: &str) -> Result<()> {
        self.call(|tx| {
            Request::Write(
                ClipboardContent::Html {
                    html: html.into(),
                    alt_text: alt_text.into(),
                },
                None,
                tx,
            )
        })
    }
    fn write_image(&self, png: &[u8]) -> Result<()> {
        crate::formats::validate_png(png)?;
        self.call(|tx| Request::Write(ClipboardContent::Image(png.into()), None, tx))
    }
    fn write_from_peer(&self, content: ClipboardContent, source: ClipboardSource) -> Result<()> {
        if let ClipboardContent::Image(png) = &content {
            crate::formats::validate_png(png)?;
        }
        self.call(|tx| Request::Write(content, Some(source), tx))
    }
    fn read_from_other_peer(&self, source: ClipboardSource) -> Result<Option<ClipboardSnapshot>> {
        self.call(|tx| Request::ReadFromOtherPeer(source, tx))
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
    fn write_from_peer(&mut self, content: ClipboardContent) -> Result<()> {
        self.write(content)
    }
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
        let own = OWN_WRITE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let sequence = self.backend.sequence();
        if self.seen != sequence {
            self.seen = sequence;
            if own.as_ref().is_some_and(|write| write.sequence == sequence)
                || self.backend.owns_change()
            {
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
            Request::ReadExternalChange(tx) => {
                let _ =
                    tx.send(self.backend.read().map(|snapshot| {
                        peer_source(snapshot.sequence).is_none().then_some(snapshot)
                    }));
            }
            Request::ReadFromOtherPeer(source, tx) => {
                let _ = tx.send(self.read_from_other_peer(source));
            }
            Request::Write(content, source, tx) => {
                let result = record_write(source, || {
                    let result = if source.is_some() {
                        self.backend.write_from_peer(content)
                    } else {
                        self.backend.write(content)
                    };
                    self.seen = self.backend.sequence();
                    let written = result.is_ok().then_some(self.seen);
                    (result, written)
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
    fn read_from_other_peer(
        &mut self,
        source: ClipboardSource,
    ) -> Result<Option<ClipboardSnapshot>> {
        let sequence = self.backend.sequence();
        let Some(origin) = peer_source(sequence).filter(|origin| *origin != source) else {
            return Ok(None);
        };
        let snapshot = self.backend.read()?;
        Ok(
            (sequence == snapshot.sequence && peer_source(sequence) == Some(origin))
                .then_some(snapshot),
        )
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

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Clone, Default)]
    struct TestClipboard(Arc<Mutex<(u64, Vec<ClipboardContent>)>>);

    impl Backend for TestClipboard {
        fn sequence(&self) -> u64 {
            self.0.lock().unwrap().0
        }
        fn read(&mut self) -> Result<ClipboardSnapshot> {
            let board = self.0.lock().unwrap();
            Ok(ClipboardSnapshot {
                sequence: board.0,
                contents: board.1.clone(),
                file_provider: None,
            })
        }
        fn write(&mut self, content: ClipboardContent) -> Result<()> {
            let mut board = self.0.lock().unwrap();
            board.0 += 1;
            board.1 = vec![content];
            Ok(())
        }
        fn files(&mut self, _: Vec<FileDescriptor>, _: Arc<dyn FileContentProvider>) -> Result<()> {
            unreachable!()
        }
    }

    #[test]
    fn a_peer_write_is_visible_only_to_another_peer_until_the_clipboard_changes() {
        let clipboard = TestClipboard::default();
        let mut writer = Worker::new(clipboard.clone());
        let mut reader = Worker::new(clipboard.clone());
        let item = ClipboardContent::Text("Copied on a peer".into());
        let (tx, rx) = mpsc::channel();
        writer.handle(Request::Write(item.clone(), Some([1; 32]), tx));
        rx.recv().unwrap().unwrap();
        assert!(reader.read_from_other_peer([1; 32]).unwrap().is_none());
        assert_eq!(
            reader
                .read_from_other_peer([2; 32])
                .unwrap()
                .unwrap()
                .contents,
            std::slice::from_ref(&item)
        );

        let (tx, rx) = mpsc::channel();
        reader.handle(Request::ReadExternalChange(tx));
        assert!(rx.recv().unwrap().unwrap().is_none());

        // Copying the same text locally makes it a new generation.
        clipboard.clone().write(item).unwrap();
        assert!(reader.read_from_other_peer([2; 32]).unwrap().is_none());
    }
}
