use super::*;
use crate::worker::{after_write, writing_if};
use objc2_app_kit::NSPasteboardNameDrag;
use std::sync::atomic::{AtomicU64, Ordering};

static TEMPORARY_GENERATION: AtomicU64 = AtomicU64::new(u64::MAX);

pub(super) fn is_temporary(sequence: u64) -> bool {
    after_write(|| is_temporary_generation(sequence))
}

fn is_temporary_generation(sequence: u64) -> bool {
    TEMPORARY_GENERATION.load(Ordering::Relaxed) == sequence
}

/// Reads the generation of the system drag pasteboard.
pub fn drag_change_count() -> u64 {
    // SAFETY: AppKit exports the immutable standard pasteboard name.
    autoreleasepool(|_| {
        NSPasteboard::pasteboardWithName(unsafe { NSPasteboardNameDrag }).changeCount() as u64
    })
}

/// Samples local file URLs only when the system drag pasteboard has changed.
pub fn drag_file_paths(previous: u64) -> Option<(u64, Vec<PathBuf>)> {
    autoreleasepool(|_| {
        // SAFETY: AppKit exports the immutable standard pasteboard name.
        let board = NSPasteboard::pasteboardWithName(unsafe { NSPasteboardNameDrag });
        let sequence = board.changeCount() as u64;
        if sequence == previous {
            return None;
        }
        let mut paths = Vec::new();
        if let Some(items) = board.pasteboardItems() {
            for item in items.iter() {
                let Some(url) = item
                    .stringForType(&NSString::from_str(FILE_URL))
                    .and_then(|value| NSURL::URLWithString(&value))
                else {
                    continue;
                };
                if url.isFileURL()
                    && url
                        .host()
                        .is_none_or(|host| host.is_empty() || host.to_string() == "localhost")
                    && let Some(path) = url.filePathURL().and_then(|url| url.path())
                {
                    paths.push(PathBuf::from(path.to_string()));
                }
            }
        }
        (sequence == board.changeCount() as u64).then_some((sequence, paths))
    })
}

type ItemData = Vec<(String, Vec<u8>)>;

// Keep the native pasteboard access at the boundary so tests can use in-memory items.
trait Pasteboard {
    fn generation(&self) -> u64;
    fn items(&self) -> Vec<Retained<NSPasteboardItem>>;
    fn replace(&self, items: &[Retained<NSPasteboardItem>]) -> Result<()>;
}

impl Pasteboard for NSPasteboard {
    fn generation(&self) -> u64 {
        self.changeCount() as u64
    }

    fn items(&self) -> Vec<Retained<NSPasteboardItem>> {
        self.pasteboardItems()
            .map_or_else(Vec::new, |items| items.to_vec())
    }

    fn replace(&self, items: &[Retained<NSPasteboardItem>]) -> Result<()> {
        self.clearContents();
        if items.is_empty() {
            return Ok(());
        }
        let objects: Vec<&ProtocolObject<dyn NSPasteboardWriting>> = items
            .iter()
            .map(|item| ProtocolObject::from_ref(&**item))
            .collect();
        check(self.writeObjects(&NSArray::from_slice(&objects)))
    }
}

/// A complete pasteboard backup and the local paths to publish once the target is active.
pub struct PreparedFilePaste {
    previous: u64,
    saved: Vec<ItemData>,
    paths: Vec<PathBuf>,
}

impl PreparedFilePaste {
    /// Reads every available format. Call on a worker because a format can be promised.
    pub fn new(paths: Vec<PathBuf>) -> Result<Self> {
        autoreleasepool(|_| Self::save(&*NSPasteboard::generalPasteboard(), paths))
    }

    fn save(board: &impl Pasteboard, paths: Vec<PathBuf>) -> Result<Self> {
        let previous = board.generation();
        if is_temporary(previous) {
            return Err(Error::Platform("another file paste is active".into()));
        }
        let mut saved = Vec::new();
        for item in board.items() {
            let mut copy = Vec::new();
            for kind in item.types().iter() {
                let data = item
                    .dataForType(&kind)
                    .ok_or_else(|| Error::Platform("cannot save all clipboard formats".into()))?;
                copy.push((kind.to_string(), data.to_vec()));
            }
            saved.push(copy);
        }
        Ok(Self {
            previous,
            saved,
            paths,
        })
    }

    /// Publishes the temporary file URLs if the clipboard still matches the saved generation.
    pub fn publish(self) -> Result<TemporaryFilePaste> {
        autoreleasepool(|_| {
            let sequence = self.publish_to(&*NSPasteboard::generalPasteboard())?;
            Ok(TemporaryFilePaste {
                saved: self.saved,
                sequence,
            })
        })
    }

    fn publish_to(&self, board: &impl Pasteboard) -> Result<u64> {
        let mut files = Vec::with_capacity(self.paths.len());
        for path in &self.paths {
            let path = path
                .to_str()
                .ok_or_else(|| Error::Invalid("file path must be UTF-8".into()))?;
            let url = NSURL::fileURLWithPath(&NSString::from_str(path))
                .absoluteString()
                .ok_or_else(|| Error::Invalid("cannot encode file URL".into()))?;
            let item = NSPasteboardItem::new();
            check(item.setString_forType(&url, &NSString::from_str(FILE_URL)))?;
            files.push(item);
        }
        writing_if(|| {
            if board.generation() != self.previous {
                return (
                    Err(Error::Platform("clipboard changed while saving".into())),
                    None,
                );
            }
            let result = board.replace(&files);
            if result.is_err() {
                let _ = restore(board, &self.saved);
            }
            let generation = board.generation();
            if result.is_ok() {
                TEMPORARY_GENERATION.store(generation, Ordering::Relaxed);
            }
            (result.map(|_| generation), Some(generation))
        })
    }
}

/// Restores all original clipboard item formats when released, unless the clipboard changed.
pub struct TemporaryFilePaste {
    sequence: u64,
    saved: Vec<ItemData>,
}

impl Drop for TemporaryFilePaste {
    fn drop(&mut self) {
        autoreleasepool(|_| {
            restore_if_current(
                &*NSPasteboard::generalPasteboard(),
                self.sequence,
                &self.saved,
            );
        });
    }
}

fn restore_if_current(board: &impl Pasteboard, sequence: u64, saved: &[ItemData]) {
    writing_if(|| {
        if board.generation() == sequence {
            if let Err(error) = restore(board, saved) {
                tracing::warn!(%error, "could not restore clipboard after the file paste");
            }
            ((), Some(board.generation()))
        } else {
            // Keep an intervening clipboard write and its notification.
            ((), None)
        }
    });
}

fn restore(board: &impl Pasteboard, saved: &[ItemData]) -> Result<()> {
    let mut items = Vec::with_capacity(saved.len());
    for item in saved {
        let restored = NSPasteboardItem::new();
        for (kind, bytes) in item {
            check(restored.setData_forType(&NSData::with_bytes(bytes), &NSString::from_str(kind)))?;
        }
        items.push(restored);
    }
    board.replace(&items)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ClipboardEvent,
        worker::{Request, Worker},
    };
    use std::{
        cell::{Cell, RefCell},
        sync::mpsc,
    };

    #[derive(Default)]
    struct FakePasteboard {
        generation: Cell<u64>,
        items: RefCell<Vec<Retained<NSPasteboardItem>>>,
    }

    impl Pasteboard for FakePasteboard {
        fn generation(&self) -> u64 {
            self.generation.get()
        }

        fn items(&self) -> Vec<Retained<NSPasteboardItem>> {
            self.items.borrow().clone()
        }

        fn replace(&self, items: &[Retained<NSPasteboardItem>]) -> Result<()> {
            self.generation.set(self.generation() + 1);
            self.items.replace(items.to_vec());
            Ok(())
        }
    }

    impl Backend for FakePasteboard {
        fn sequence(&self) -> u64 {
            self.generation()
        }
        fn read(&mut self) -> Result<ClipboardSnapshot> {
            panic!("clipboard watcher must only inspect the generation")
        }
        fn write(&mut self, _: ClipboardContent) -> Result<()> {
            panic!("test writes its own fake clipboard items")
        }
        fn files(&mut self, _: Vec<FileDescriptor>, _: Arc<dyn FileContentProvider>) -> Result<()> {
            panic!("test writes its own fake clipboard items")
        }
    }

    #[test]
    fn temporary_paste_preserves_every_format_without_notifying_sync() {
        autoreleasepool(|_| {
            let directory = tempfile::tempdir().unwrap();
            let paths = vec![directory.path().join("Paste me.txt")];
            let board = FakePasteboard::default();
            let original = vec![
                vec![
                    (TEXT.into(), b"old text".to_vec()),
                    (HTML.into(), b"<b>old text</b>".to_vec()),
                ],
                vec![("com.example.custom".into(), vec![0, 1, 255])],
            ];
            restore(&board, &original).unwrap();
            let mut worker = Worker::new(board);
            let (watch, changes) = mpsc::sync_channel(1);
            let (reply, ready) = mpsc::channel();
            worker.handle(Request::Watch(watch, reply));
            ready.recv().unwrap().unwrap();

            let saved = PreparedFilePaste::save(&worker.backend, paths.clone()).unwrap();
            let sequence = saved.publish_to(&worker.backend).unwrap();
            assert!(is_temporary(sequence));
            let items = worker.backend.items();
            assert_eq!(items.len(), 1);
            assert!(
                items[0]
                    .stringForType(&NSString::from_str(FILE_URL))
                    .unwrap()
                    .to_string()
                    .ends_with("/Paste%20me.txt")
            );
            worker.changed();
            assert_eq!(changes.try_recv(), Err(mpsc::TryRecvError::Empty));
            restore_if_current(&worker.backend, sequence, &saved.saved);
            worker.changed();
            assert_eq!(changes.try_recv(), Err(mpsc::TryRecvError::Empty));
            assert_eq!(
                PreparedFilePaste::save(&worker.backend, paths.clone())
                    .unwrap()
                    .saved,
                original
            );

            let stale = PreparedFilePaste::save(&worker.backend, paths.clone()).unwrap();
            let new_copy = vec![vec![(TEXT.into(), b"new text".to_vec())]];
            restore(&worker.backend, &new_copy).unwrap();
            assert!(stale.publish_to(&worker.backend).is_err());
            worker.changed();
            assert_eq!(
                changes.try_recv().unwrap(),
                ClipboardEvent {
                    sequence: worker.backend.generation()
                }
            );

            let saved = PreparedFilePaste::save(&worker.backend, paths.clone()).unwrap();
            let sequence = saved.publish_to(&worker.backend).unwrap();
            let newer_copy = vec![vec![(TEXT.into(), b"even newer text".to_vec())]];
            restore(&worker.backend, &newer_copy).unwrap();
            restore_if_current(&worker.backend, sequence, &saved.saved);
            worker.changed();
            assert_eq!(
                changes.try_recv().unwrap(),
                ClipboardEvent {
                    sequence: worker.backend.generation()
                }
            );
            assert_eq!(
                PreparedFilePaste::save(&worker.backend, paths)
                    .unwrap()
                    .saved,
                newer_copy
            );
        });
    }
}
