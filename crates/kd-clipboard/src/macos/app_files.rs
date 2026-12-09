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

/// A complete pasteboard backup and the local paths to publish once the target is active.
pub struct PreparedFilePaste {
    previous: u64,
    saved: Vec<ItemData>,
    paths: Vec<PathBuf>,
}

impl PreparedFilePaste {
    /// Reads every available format. Call on a worker because a format can be promised.
    pub fn new(paths: Vec<PathBuf>) -> Result<Self> {
        autoreleasepool(|_| {
            let board = NSPasteboard::generalPasteboard();
            let previous = board.changeCount() as u64;
            if is_temporary(previous) {
                return Err(Error::Platform("another file paste is active".into()));
            }
            let mut saved = Vec::new();
            if let Some(items) = board.pasteboardItems() {
                for item in items.iter() {
                    let mut copy = Vec::new();
                    for kind in item.types().iter() {
                        let data = item.dataForType(&kind).ok_or_else(|| {
                            Error::Platform("cannot save all clipboard formats".into())
                        })?;
                        copy.push((kind.to_string(), data.to_vec()));
                    }
                    saved.push(copy);
                }
            }
            Ok(Self {
                previous,
                saved,
                paths,
            })
        })
    }

    /// Publishes the temporary file URLs if the clipboard still matches the saved generation.
    pub fn publish(self) -> Result<TemporaryFilePaste> {
        autoreleasepool(|_| {
            let board = NSPasteboard::generalPasteboard();
            let mut files = Vec::with_capacity(self.paths.len());
            for path in self.paths {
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
            let sequence = writing_if(|| {
                if board.changeCount() as u64 != self.previous {
                    return (
                        Err(Error::Platform("clipboard changed while saving".into())),
                        None,
                    );
                }
                let result = publish(&board, &files);
                if result.is_err() {
                    let _ = restore(&board, &self.saved);
                }
                let generation = board.changeCount() as u64;
                if result.is_ok() {
                    TEMPORARY_GENERATION.store(generation, Ordering::Relaxed);
                }
                (result.map(|_| generation), Some(generation))
            })?;
            Ok(TemporaryFilePaste {
                saved: self.saved,
                sequence,
            })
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
            let board = NSPasteboard::generalPasteboard();
            writing_if(|| {
                if board.changeCount() as u64 == self.sequence {
                    if let Err(error) = restore(&board, &self.saved) {
                        tracing::warn!(%error, "could not restore clipboard after the file paste");
                    }
                    ((), Some(board.changeCount() as u64))
                } else {
                    // Keep an intervening clipboard write and its notification.
                    ((), None)
                }
            });
        });
    }
}

fn restore(board: &NSPasteboard, saved: &[ItemData]) -> Result<()> {
    let mut items = Vec::with_capacity(saved.len());
    for item in saved {
        let restored = NSPasteboardItem::new();
        for (kind, bytes) in item {
            check(restored.setData_forType(&NSData::with_bytes(bytes), &NSString::from_str(kind)))?;
        }
        items.push(restored);
    }
    publish(board, &items)
}

fn publish(board: &NSPasteboard, items: &[Retained<NSPasteboardItem>]) -> Result<()> {
    board.clearContents();
    if items.is_empty() {
        return Ok(());
    }
    let objects: Vec<&ProtocolObject<dyn NSPasteboardWriting>> = items
        .iter()
        .map(|item| ProtocolObject::from_ref(&**item))
        .collect();
    check(board.writeObjects(&NSArray::from_slice(&objects)))
}
