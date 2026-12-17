use std::io;

use kd_clipboard::{FileContentProvider, FileDescriptor};
use kd_session::runtime::{
    ClipboardFileReader, clipboard_file_descriptors, pull_clipboard_file, send_clipboard_file,
};

use super::*;

pub(super) struct Files {
    sequence: u64,
    descriptors: Vec<FileDescriptor>,
    provider: Arc<dyn FileContentProvider>,
}

impl State {
    pub(super) fn offer_files(
        &self,
        snapshot: &ClipboardSnapshot,
        offer: &mut wire::ClipboardOffer,
    ) -> Result<()> {
        let Some(provider) = snapshot.file_provider.clone() else {
            return Ok(());
        };
        let Some(descriptors) = snapshot.contents.iter().find_map(|content| {
            if let ClipboardContent::Files(entries) = content {
                Some(entries)
            } else {
                None
            }
        }) else {
            return Ok(());
        };
        kd_clipboard::validate_files(descriptors)?;
        offer.files = descriptors
            .iter()
            .map(|entry| wire::FileEntry {
                name: entry.path.rsplit('/').next().unwrap_or_default().into(),
                size: entry.size,
                modified_unix_ms: entry
                    .modified_unix_ms
                    .and_then(|value| value.try_into().ok()),
                relative_path: entry.path.clone(),
                kind: if entry.is_directory {
                    wire::FileKind::Directory
                } else {
                    wire::FileKind::Regular
                } as i32,
            })
            .collect();
        offer.formats.push(Format::Files as i32);
        *self.files.lock().expect("sharing clipboard offer poisoned") = Some(Files {
            sequence: offer.sequence,
            descriptors: descriptors.clone(),
            provider,
        });
        Ok(())
    }

    pub(super) async fn accept_files(
        self: Arc<Self>,
        sequence: u64,
        clipboard: Arc<dyn Clipboard>,
        entries: Vec<wire::FileEntry>,
    ) -> Result<()> {
        let descriptors = clipboard_file_descriptors(&entries)?;
        let provider = Arc::new(Remote {
            state: Arc::downgrade(&self),
            sequence,
            descriptors: descriptors.clone(),
            runtime: tokio::runtime::Handle::current(),
        });
        tokio::task::spawn_blocking(move || {
            self.check_incoming(sequence)?;
            clipboard.write_files_deferred(descriptors, provider)?;
            Ok(())
        })
        .await
        .map_err(|_| Error::Closed)?
    }

    pub(super) async fn serve_file(
        &self,
        send: MessageSender,
        mut receive: MessageReceiver,
    ) -> Result<()> {
        self.alive()?;
        let message = tokio::time::timeout(CLIPBOARD_TIMEOUT, receive.recv())
            .await
            .map_err(|_| Error::Timeout)??;
        let Some(Payload::OpenRead(read)) = message.payload else {
            return Err(Error::PermissionDenied);
        };
        if !read.path.is_empty()
            || read.offset != 0
            || read.request_id == 0
            || !read.prefix_checksum.is_empty()
            || read.app_view_file_id != 0
        {
            return Err(Error::PermissionDenied);
        }
        let (provider, size) = {
            let files = self.files.lock().expect("sharing clipboard offer poisoned");
            let files = files
                .as_ref()
                .filter(|files| files.sequence == read.clipboard_sequence)
                .ok_or(Error::PermissionDenied)?;
            let descriptor = files
                .descriptors
                .get(read.clipboard_file_index as usize)
                .filter(|entry| !entry.is_directory)
                .ok_or(Error::PermissionDenied)?;
            (files.provider.clone(), descriptor.size)
        };
        let mut closed = self.closed.subscribe();
        tokio::select! {
            biased;
            _ = closed.wait_for(|closed| *closed) => Err(Error::PermissionDenied),
            result = send_clipboard_file(send, &mut receive, read, size, provider, || self.alive()) => result,
        }
    }
}

struct Remote {
    state: Weak<State>,
    sequence: u64,
    descriptors: Vec<FileDescriptor>,
    runtime: tokio::runtime::Handle,
}

impl FileContentProvider for Remote {
    fn open(&self, index: usize) -> io::Result<Box<dyn io::Read + Send>> {
        let state = self
            .state
            .upgrade()
            .ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "clipboard session ended"))?;
        state.alive().map_err(io::Error::other)?;
        let session = state
            .session
            .upgrade()
            .ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "clipboard session ended"))?;
        let size = self
            .descriptors
            .get(index)
            .filter(|entry| !entry.is_directory)
            .ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "invalid clipboard file index")
            })?
            .size;
        let read = wire::OpenRead {
            clipboard_sequence: self.sequence,
            clipboard_file_index: index as u32,
            ..Default::default()
        };
        let (chunks, reader) = mpsc::channel(2);
        self.runtime.spawn(async move {
            let mut closed = state.closed.subscribe();
            let result = pull_clipboard_file(
                &session,
                read,
                size,
                chunks.clone(),
                || state.alive(),
                async {
                    let _ = closed.wait_for(|closed| *closed).await;
                },
            )
            .await;
            let _ = chunks
                .send(result.map(|()| Vec::new()).map_err(io::Error::other))
                .await;
        });
        Ok(Box::new(ClipboardFileReader::new(reader)))
    }
}
