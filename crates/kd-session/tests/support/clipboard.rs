#![allow(dead_code)]
use kd_clipboard::*;
use std::{
    io,
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
        mpsc,
    },
};

type SnapshotState = (
    u64,
    Vec<ClipboardContent>,
    Option<Arc<dyn FileContentProvider>>,
);

#[derive(Default)]
pub struct FakeClipboard {
    state: Mutex<SnapshotState>,
    subscribers: Mutex<Vec<mpsc::Sender<ClipboardEvent>>>,
    pub writes: AtomicUsize,
    pub watchers: AtomicUsize,
}
impl FakeClipboard {
    pub fn external(
        &self,
        contents: Vec<ClipboardContent>,
        provider: Option<Arc<dyn FileContentProvider>>,
    ) {
        let mut state = self.state.lock().unwrap();
        state.0 += 1;
        state.1 = contents;
        state.2 = provider;
        let event = ClipboardEvent { sequence: state.0 };
        drop(state);
        self.subscribers
            .lock()
            .unwrap()
            .retain(|tx| tx.send(event).is_ok());
    }
    fn write(
        &self,
        contents: Vec<ClipboardContent>,
        provider: Option<Arc<dyn FileContentProvider>>,
    ) -> Result<()> {
        self.writes.fetch_add(1, Ordering::SeqCst);
        // Deliberately notify on remote writes to exercise the session's loop guard.
        self.external(contents, provider);
        Ok(())
    }
    pub fn contents(&self) -> Vec<ClipboardContent> {
        self.state.lock().unwrap().1.clone()
    }
}
impl Clipboard for FakeClipboard {
    fn read(&self) -> Result<ClipboardSnapshot> {
        let state = self.state.lock().unwrap();
        Ok(ClipboardSnapshot {
            sequence: state.0,
            contents: state.1.clone(),
            file_provider: state.2.clone(),
        })
    }
    fn write_text(&self, text: &str) -> Result<()> {
        self.write(vec![ClipboardContent::Text(text.into())], None)
    }
    fn write_html(&self, html: &str, alt_text: &str) -> Result<()> {
        self.write(
            vec![
                ClipboardContent::Html {
                    html: html.into(),
                    alt_text: alt_text.into(),
                },
                ClipboardContent::Text(alt_text.into()),
            ],
            None,
        )
    }
    fn write_image(&self, png: &[u8]) -> Result<()> {
        self.write(vec![ClipboardContent::Image(png.to_vec())], None)
    }
    fn write_files_deferred(
        &self,
        descriptors: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()> {
        self.write(vec![ClipboardContent::Files(descriptors)], Some(provider))
    }
    fn watch(&self) -> Result<ClipboardEvents> {
        let (tx, rx) = mpsc::channel();
        self.subscribers.lock().unwrap().push(tx);
        self.watchers.fetch_add(1, Ordering::SeqCst);
        Ok(rx)
    }
}
pub struct BytesProvider {
    pub bytes: Vec<u8>,
    pub opens: AtomicUsize,
}
impl FileContentProvider for BytesProvider {
    fn open(&self, index: usize) -> io::Result<Box<dyn io::Read + Send>> {
        assert_eq!(index, 0);
        self.opens.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(io::Cursor::new(self.bytes.clone())))
    }
}
