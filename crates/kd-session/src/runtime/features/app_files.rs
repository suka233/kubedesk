use std::{
    collections::BTreeMap,
    io::{self, Read},
    path::PathBuf,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use kd_clipboard::{FileContentProvider, FileDescriptor, LocalFiles};
use tokio::sync::{Semaphore, mpsc, oneshot};

use super::{
    ChannelKind, Context, Error, FeatureHandle, MessageReceiver, MessageSender, Payload,
    Permission, Result, Role, SessionEnd, clipboard, message, wire,
};
use wire::{AppViewFiles as Selection, AppViewFilesAction as Action};

pub(in crate::runtime) const MAX_ENTRIES: usize = 4096;

pub(super) struct AppFiles {
    next: AtomicU64,
    source: Mutex<Option<LocalOffer>>,
    peer: Mutex<Option<Selection>>,
    upload: Mutex<Option<(u64, oneshot::Sender<bool>)>>,
    take: Mutex<Option<(u64, oneshot::Sender<bool>)>>,
    reads: Semaphore,
}

impl Default for AppFiles {
    fn default() -> Self {
        Self {
            next: AtomicU64::new(0),
            source: Mutex::new(None),
            peer: Mutex::new(None),
            upload: Mutex::new(None),
            take: Mutex::new(None),
            reads: Semaphore::new(kd_fs::MAX_TRANSFERS),
        }
    }
}

struct LocalOffer {
    selection: Selection,
    files: Arc<LocalFiles>,
    epoch: u64,
    ready: bool,
}

fn descriptor_entries(files: &LocalFiles) -> Vec<wire::AppViewFile> {
    let mut directories = BTreeMap::new();
    files
        .descriptors()
        .iter()
        .enumerate()
        .map(|(index, entry)| {
            let (parent_index, name) = entry
                .path
                .rsplit_once('/')
                .map_or((None, entry.path.as_str()), |(parent, name)| {
                    (Some(directories[parent]), name)
                });
            if entry.is_directory {
                directories.insert(entry.path.as_str(), index as u32);
            }
            wire::AppViewFile {
                name: name.into(),
                size: entry.size,
                parent_index,
                directory: entry.is_directory,
            }
        })
        .collect()
}

fn validate(selection: &Selection) -> Result<Vec<FileDescriptor>> {
    if selection.id == 0 || selection.display_id == 0 || selection.files.len() > MAX_ENTRIES {
        return Err(Error::Protocol("invalid application file selection"));
    }
    let mut entries: Vec<FileDescriptor> = Vec::with_capacity(selection.files.len());
    for child in &selection.files {
        if child.name.contains('/') || child.name.encode_utf16().count() >= 260 {
            return Err(Error::Protocol("invalid application file name"));
        }
        let path = if let Some(parent) = child.parent_index {
            let parent = entries
                .get(parent as usize)
                .filter(|parent| parent.is_directory)
                .ok_or(Error::Protocol("invalid application file parent"))?;
            format!("{}/{}", parent.path, child.name)
        } else {
            child.name.clone()
        };
        if path.encode_utf16().count() >= 260 {
            return Err(Error::Protocol("application file name is too long"));
        }
        entries.push(FileDescriptor {
            path,
            size: child.size,
            modified_unix_ms: None,
            is_directory: child.directory,
        });
    }
    kd_clipboard::validate_files(&entries)?;
    if entries
        .iter()
        .try_fold(0u64, |sum, entry| sum.checked_add(entry.size))
        .is_none()
    {
        return Err(Error::Protocol("application file selection is too large"));
    }
    Ok(entries)
}

impl Context {
    fn require_app_files(&self, upload: bool) -> Result<u64> {
        if !self
            .session
            .ready()
            .is_some_and(|ready| ready.negotiated.app_view_input_details)
        {
            return Err(Error::Unsupported("application file drops"));
        }
        self.negotiated(ChannelKind::File)?;
        self.negotiated(ChannelKind::Clipboard)?;
        self.require(Permission::View)?;
        self.require(Permission::Input)?;
        self.require(if upload {
            Permission::FileWrite
        } else {
            Permission::FileRead
        })?;
        self.require(if upload {
            Permission::ClipboardWrite
        } else {
            Permission::ClipboardRead
        })?;
        clipboard::collaboration_epoch(self).ok_or(Error::PermissionDenied)
    }

    fn offer_app_files(
        &self,
        upload: bool,
        display_id: u64,
        window_id: u64,
        files: LocalFiles,
    ) -> Result<Selection> {
        let epoch = self.require_app_files(upload)?;
        let id = 2 * (self.app_files.next.fetch_add(1, Ordering::Relaxed) + 1) - u64::from(!upload);
        let selection = Selection {
            id,
            display_id,
            files: descriptor_entries(&files),
            action: if upload {
                Action::Upload
            } else {
                Action::Offer
            } as i32,
            drop_point: None,
            window_id,
        };
        validate(&selection)?;
        let mut source = self.app_files.source.lock().expect("app file offer");
        if source.is_some() {
            return Err(Error::Protocol("application file selection already active"));
        }
        *source = Some(LocalOffer {
            selection: selection.clone(),
            files: Arc::new(files),
            epoch,
            ready: upload,
        });
        Ok(selection)
    }

    fn clear_app_files(&self, id: u64) -> Option<Selection> {
        let mut source = self.app_files.source.lock().expect("app file offer");
        if id == 0
            || source
                .as_ref()
                .is_some_and(|source| source.selection.id == id)
        {
            return source.take().map(|source| source.selection);
        }
        None
    }

    fn allowed_source(&self, id: u64, epoch: u64, upload: bool) -> Result<()> {
        if self.require_app_files(upload)? != epoch
            || !self
                .app_files
                .source
                .lock()
                .expect("app file offer")
                .as_ref()
                .is_some_and(|source| source.selection.id == id && source.ready)
        {
            return Err(Error::PermissionDenied);
        }
        Ok(())
    }
}

struct UploadLease<'a> {
    ctx: &'a Context,
    id: u64,
}

struct DragReply<'a> {
    files: &'a AppFiles,
    id: u64,
}

impl Drop for DragReply<'_> {
    fn drop(&mut self) {
        let mut reply = self.files.take.lock().expect("drag reply");
        if reply.as_ref().is_some_and(|(id, _)| *id == self.id) {
            reply.take();
        }
    }
}
impl Drop for UploadLease<'_> {
    fn drop(&mut self) {
        self.ctx.clear_app_files(self.id);
        self.ctx
            .app_files
            .upload
            .lock()
            .expect("upload reply")
            .take();
    }
}

/// A verified remote drag selection. Opens file contents on demand through the file channel.
#[derive(Clone)]
pub struct AppViewRemoteFiles {
    context: Weak<Context>,
    entries: Vec<FileDescriptor>,
    id: u64,
    epoch: u64,
    upload: bool,
}

impl AppViewRemoteFiles {
    fn new(context: &Arc<Context>, selection: &Selection, upload: bool) -> Result<Self> {
        Ok(Self {
            context: Arc::downgrade(context),
            entries: validate(selection)?,
            id: selection.id,
            epoch: context.require_app_files(upload)?,
            upload,
        })
    }

    /// Portable file descriptors in their original index order.
    pub fn descriptors(&self) -> &[FileDescriptor] {
        &self.entries
    }

    fn allowed(&self, context: &Context) -> Result<()> {
        if context.require_app_files(self.upload)? != self.epoch {
            return Err(Error::PermissionDenied);
        }
        Ok(())
    }

    /// Checks that the session and the permissions behind this selection are still live.
    pub fn available(&self) -> bool {
        self.context
            .upgrade()
            .is_some_and(|context| self.allowed(&context).is_ok())
    }

    /// Stages the whole selection in a private directory, removed on failure.
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    pub fn stage(&self) -> Result<tempfile::TempDir> {
        let context = self.context.upgrade().ok_or(Error::Closed)?;
        self.allowed(&context)?;
        let directory = tempfile::Builder::new().prefix("app-files-").tempdir()?;
        let provider: Arc<dyn FileContentProvider> = Arc::new(self.clone());
        kd_clipboard::materialize_files(&self.entries, &provider, directory.path())?;
        self.allowed(&context)?;
        Ok(directory)
    }
}

impl FileContentProvider for AppViewRemoteFiles {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let size = self
            .entries
            .get(index)
            .filter(|entry| !entry.is_directory)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid drag file index"))?
            .size;
        let ctx = self
            .context
            .upgrade()
            .ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "file session ended"))?;
        self.allowed(&ctx).map_err(io::Error::other)?;
        let (tx, chunks) = mpsc::channel(2);
        let context = ctx.clone();
        let files = self.clone();
        ctx.spawn(async move {
            let direction = if files.upload { "upload" } else { "download" };
            tracing::info!(
                event = "app_file_channel",
                direction,
                role = "receiver",
                status = "starting",
                bytes = size,
            );
            let read = wire::OpenRead {
                app_view_file_id: files.id,
                clipboard_file_index: index as u32,
                ..Default::default()
            };
            let result = clipboard::pull_data(
                &context.session,
                read,
                size,
                tx.clone(),
                || files.allowed(&context),
                async {
                    let mut grants = context.session.permission_changes();
                    while files.allowed(&context).is_ok() && grants.changed().await.is_ok() {}
                },
            )
            .await;
            log_channel_end(direction, "receiver", &result);
            let _ = tx
                .send(result.map(|_| Vec::new()).map_err(io::Error::other))
                .await;
            Ok(())
        })
        .map_err(io::Error::other)?;
        Ok(Box::new(clipboard::NetworkReader {
            chunks,
            current: io::Cursor::new(Vec::new()),
            completed: false,
        }))
    }
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    read: wire::OpenRead,
) -> Result<()> {
    let id = read.app_view_file_id;
    let upload = ctx.session.info().role == Role::Controller;
    let direction = if upload { "upload" } else { "download" };
    tracing::info!(
        event = "app_file_channel",
        direction,
        role = "sender",
        status = "starting"
    );
    let result = async {
        let _read = ctx
            .app_files
            .reads
            .try_acquire()
            .map_err(|_| Error::Unavailable)?;
        let epoch = ctx.require_app_files(upload)?;
        if !read.path.is_empty()
            || read.offset != 0
            || !read.prefix_checksum.is_empty()
            || read.clipboard_sequence != 0
            || read.request_id != if upload { 1 } else { 2 }
        {
            return Err(Error::Protocol("invalid application file request"));
        }
        let (size, provider) = {
            let source = ctx.app_files.source.lock().expect("app file offer");
            let source = source
                .as_ref()
                .filter(|source| source.selection.id == id && source.ready && source.epoch == epoch)
                .ok_or(Error::PermissionDenied)?;
            let entry = source
                .files
                .descriptors()
                .get(read.clipboard_file_index as usize)
                .filter(|entry| !entry.is_directory)
                .ok_or(Error::PermissionDenied)?;
            (entry.size, source.files.clone())
        };
        clipboard::send_data(
            sender.clone(),
            receiver,
            read.clone(),
            size,
            provider,
            || ctx.allowed_source(id, epoch, upload),
        )
        .await
    }
    .await;
    if result.is_err() {
        let _ = sender
            .send_wait(message(Payload::FileError(wire::FileError {
                request_id: read.request_id,
                code: wire::FileErrorCode::PermissionDenied as i32,
            })))
            .await;
    }
    let _ = sender.finish().await;
    log_channel_end(direction, "sender", &result);
    result
}

fn log_channel_end(direction: &str, role: &str, result: &Result<()>) {
    let error_code = match result {
        Ok(()) => "none",
        Err(Error::PermissionDenied) => "permission_denied",
        Err(Error::Unavailable) => "unavailable",
        Err(Error::Protocol(_)) => "protocol",
        Err(Error::Timeout) => "timeout",
        Err(Error::Closed | Error::Disconnected) => "closed",
        Err(Error::Io(_)) => "io",
        Err(Error::Transport(_)) => "transport",
        Err(_) => "failed",
    };
    let status = if result.is_ok() {
        "completed"
    } else {
        "failed"
    };
    tracing::info!(
        event = "app_file_channel",
        direction,
        role,
        status,
        error_code
    );
}

impl FeatureHandle {
    /// Whether the current session grants inbound and outbound application drops.
    pub fn app_view_file_permissions(&self) -> (bool, bool) {
        (
            self.context.require_app_files(true).is_ok(),
            self.context.require_app_files(false).is_ok(),
        )
    }

    /// Makes a local selection available to the host, then waits for paste injection.
    pub async fn upload_app_view_files(
        &self,
        position: wire::MouseMove,
        paths: Vec<PathBuf>,
    ) -> Result<()> {
        self.upload_app_view_window_files(position, 0, paths).await
    }

    /// Pastes dropped files into the named window of a shared application stream.
    pub async fn upload_app_view_window_files(
        &self,
        position: wire::MouseMove,
        window_id: u64,
        paths: Vec<PathBuf>,
    ) -> Result<()> {
        let ctx = &self.context;
        ctx.require_app_files(true)?;
        let files =
            tokio::task::spawn_blocking(move || LocalFiles::from_drag_paths(paths, MAX_ENTRIES))
                .await
                .map_err(|_| Error::Closed)??;
        let mut selection = ctx.offer_app_files(true, position.display_id, window_id, files)?;
        selection.drop_point = Some(position);
        let _lease = UploadLease {
            ctx,
            id: selection.id,
        };
        let (tx, rx) = oneshot::channel();
        *ctx.app_files.upload.lock().expect("upload reply") = Some((selection.id, tx));
        self.send_app_files(selection).await?;
        let mut ended = ctx.session.ended();
        tokio::select! {
            result = rx => if result.map_err(|_| Error::Closed)? { Ok(()) } else { Err(Error::PermissionDenied) },
            _ = ended.wait_for(|end| *end != SessionEnd::Open) => Err(Error::Closed),
            _ = ctx.denied(Permission::FileWrite) => Err(Error::PermissionDenied),
            _ = ctx.denied(Permission::ClipboardWrite) => Err(Error::PermissionDenied),
            _ = ctx.denied(Permission::Input) => Err(Error::PermissionDenied),
        }
    }

    /// Requests cancellation of the host drag before exposing a local drag source.
    pub async fn take_app_view_files(&self, id: u64) -> Result<AppViewRemoteFiles> {
        let ctx = &self.context;
        let offer = ctx
            .app_files
            .peer
            .lock()
            .expect("remote drag offer")
            .clone()
            .filter(|offer| offer.id == id)
            .ok_or(Error::Unavailable)?;
        let files = AppViewRemoteFiles::new(ctx, &offer, false)?;
        let (tx, rx) = oneshot::channel();
        {
            let mut taken = ctx.app_files.take.lock().expect("drag reply");
            if taken.is_some() {
                return Err(Error::Unavailable);
            }
            *taken = Some((id, tx));
        }
        let _reply = DragReply {
            files: &ctx.app_files,
            id,
        };
        self.send_app_files(Selection {
            id,
            display_id: offer.display_id,
            window_id: offer.window_id,
            action: Action::Take as i32,
            ..Default::default()
        })
        .await?;
        if tokio::time::timeout(Duration::from_secs(5), rx)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?
        {
            files.allowed(ctx)?;
            Ok(files)
        } else {
            Err(Error::PermissionDenied)
        }
    }

    /// Releases the remote selection after the system ends the local drag.
    pub async fn finish_app_view_files(&self, id: u64) -> Result<()> {
        {
            let mut remote = self
                .context
                .app_files
                .peer
                .lock()
                .expect("remote drag offer");
            if remote.as_ref().is_some_and(|offer| offer.id == id) {
                remote.take();
            }
        }
        self.send_app_files(Selection {
            id,
            action: Action::Finish as i32,
            ..Default::default()
        })
        .await
    }

    pub(in crate::runtime) async fn send_app_files(&self, selection: Selection) -> Result<()> {
        if !self
            .context
            .session
            .ready()
            .is_some_and(|ready| ready.negotiated.app_view_input_details)
        {
            return Err(Error::Unsupported("application file drops"));
        }
        self.context
            .session
            .control_sender()
            .send(message(Payload::AppViewFiles(selection)))
            .await
    }

    pub(in crate::runtime) fn update_app_files(&self, selection: &Selection) -> bool {
        let ctx = &self.context;
        let id = selection.id;
        match selection.action() {
            Action::Offer
                if id % 2 == 1
                    && ctx.require_app_files(false).is_ok()
                    && validate(selection).is_ok() =>
            {
                *ctx.app_files.peer.lock().expect("remote drag offer") = Some(selection.clone());
                true
            }
            Action::Finish if id % 2 == 1 => {
                let mut peer = ctx.app_files.peer.lock().expect("remote drag offer");
                if peer.as_ref().is_some_and(|offer| offer.id == id) {
                    peer.take();
                    true
                } else {
                    false
                }
            }
            action @ (Action::Ready | Action::Uploaded | Action::Rejected) if id != 0 => {
                let (slot, success) = if id % 2 == 1 {
                    (&ctx.app_files.take, action == Action::Ready)
                } else {
                    (&ctx.app_files.upload, action == Action::Uploaded)
                };
                let mut slot = slot.lock().expect("app file reply");
                if slot.as_ref().is_some_and(|(pending, _)| *pending == id)
                    && let Some((_, tx)) = slot.take()
                {
                    let _ = tx.send(success);
                }
                false
            }
            _ => false,
        }
    }

    #[cfg(target_os = "macos")]
    pub(in crate::runtime) fn offer_host_drag(
        &self,
        display: u64,
        window_id: u64,
        files: LocalFiles,
    ) -> Result<Selection> {
        self.context
            .offer_app_files(false, display, window_id, files)
    }

    #[cfg(target_os = "macos")]
    pub(in crate::runtime) fn ready_host_drag(&self, id: u64, display_id: u64) -> Result<()> {
        let epoch = self.context.require_app_files(false)?;
        let mut offer = self
            .context
            .app_files
            .source
            .lock()
            .expect("app file offer");
        let offer = offer
            .as_mut()
            .filter(|offer| {
                offer.selection.id == id
                    && offer.selection.display_id == display_id
                    && offer.epoch == epoch
                    && !offer.ready
            })
            .ok_or(Error::PermissionDenied)?;
        offer.ready = true;
        Ok(())
    }

    #[cfg(target_os = "macos")]
    pub(in crate::runtime) fn clear_host_drag(&self, id: u64) -> Option<Selection> {
        self.context.clear_app_files(id)
    }

    #[cfg(all(target_os = "macos", feature = "clipboard"))]
    pub(in crate::runtime) fn collect_host_drag(&self, paths: Vec<PathBuf>) -> Result<LocalFiles> {
        self.context.require_app_files(false)?;
        if let Some(root) = &self.context.options.file_root {
            let root = root.canonicalize()?;
            for path in &paths {
                if !path.canonicalize()?.starts_with(&root) {
                    return Err(Error::PermissionDenied);
                }
            }
        }
        Ok(LocalFiles::from_drag_paths(paths, MAX_ENTRIES)?)
    }

    #[cfg(all(target_os = "macos", feature = "clipboard"))]
    pub(in crate::runtime) fn receive_app_file_upload(
        &self,
        selection: &Selection,
    ) -> Result<AppViewRemoteFiles> {
        if !selection.id.is_multiple_of(2) {
            return Err(Error::Protocol("invalid file upload ID"));
        }
        AppViewRemoteFiles::new(&self.context, selection, true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(super) fn manifest(files: Vec<wire::AppViewFile>) -> Selection {
        Selection {
            id: 1,
            display_id: 1,
            files,
            ..Default::default()
        }
    }

    #[test]
    fn manifest_accepts_the_entry_limit_and_rejects_one_more() {
        let mut selection = manifest(
            (0..MAX_ENTRIES)
                .map(|index| wire::AppViewFile {
                    name: format!("item-{index}.txt"),
                    size: 1,
                    ..Default::default()
                })
                .collect(),
        );
        assert_eq!(validate(&selection).unwrap().len(), 4096);
        selection.files.push(wire::AppViewFile {
            name: "extra.txt".into(),
            ..Default::default()
        });
        assert!(matches!(
            validate(&selection),
            Err(Error::Protocol("invalid application file selection"))
        ));
    }

    #[test]
    fn manifest_rejects_size_overflow_and_nonportable_names() {
        let mut selection = manifest(vec![
            wire::AppViewFile {
                name: "large.bin".into(),
                size: u64::MAX - 1,
                ..Default::default()
            },
            wire::AppViewFile {
                name: "small.bin".into(),
                size: 1,
                ..Default::default()
            },
        ]);
        assert!(validate(&selection).is_ok());
        selection.files[1].size = 2;
        assert!(matches!(
            validate(&selection),
            Err(Error::Protocol("application file selection is too large"))
        ));

        for name in [
            "..",
            "../item.txt",
            r"dir\item.txt",
            "a/b",
            "bad\u{1f}.txt",
            &"🦀".repeat(130),
        ] {
            let selection = manifest(vec![wire::AppViewFile {
                name: name.into(),
                ..Default::default()
            }]);
            assert!(validate(&selection).is_err(), "accepted {name:?}");
        }
        let selection = manifest(vec![
            wire::AppViewFile {
                name: "Report.txt".into(),
                ..Default::default()
            },
            wire::AppViewFile {
                name: "report.txt".into(),
                ..Default::default()
            },
        ]);
        assert!(validate(&selection).is_err());
    }

    #[test]
    fn file_manifest_uses_leaf_names_and_validates_directory_indexes() {
        let directory = tempfile::tempdir().unwrap();
        let photos = directory.path().join("photos");
        std::fs::create_dir(&photos).unwrap();
        std::fs::write(photos.join("example.png"), [1, 2, 3]).unwrap();
        let files = LocalFiles::from_drag_paths(vec![photos], MAX_ENTRIES).unwrap();
        let mut selection = Selection {
            id: 2,
            display_id: 1,
            action: Action::Upload as i32,
            files: descriptor_entries(&files),
            drop_point: None,
            window_id: 0,
        };
        assert_eq!(selection.files[0].name, "photos");
        assert_eq!(selection.files[1].name, "example.png");
        assert_eq!(selection.files[1].parent_index, Some(0));
        assert_eq!(selection.files[1].size, 3);
        assert_eq!(validate(&selection).unwrap()[1].path, "photos/example.png");
        selection.files[1].parent_index = Some(1);
        assert!(validate(&selection).is_err());
        selection.files[1].parent_index = Some(0);
        selection.files[1].name = "../example.png".into();
        assert!(validate(&selection).is_err());
    }
}

#[cfg(all(
    test,
    feature = "screen",
    feature = "input",
    feature = "clipboard",
    any(target_os = "macos", target_os = "windows")
))]
mod transfers {
    use super::*;
    use crate::{
        core::{ApprovalDecision, AuthPolicy, Password},
        runtime::{
            ApprovalRequest, ExpectedPeer, HostDelegate, RegistryEncoderFactory, SecureSession,
            SessionIdentity, SessionInfo, ViewerDelegate, advertise_app_view, features::Features,
            host_hello, viewer_hello,
        },
    };
    use kd_crypto::{DeviceIdentity, MemoryKnownPeers};

    const GRANTS: [Permission; 6] = [
        Permission::View,
        Permission::Input,
        Permission::FileRead,
        Permission::FileWrite,
        Permission::ClipboardRead,
        Permission::ClipboardWrite,
    ];

    struct TrustedPeer;

    #[async_trait::async_trait(?Send)]
    impl HostDelegate for TrustedPeer {
        async fn approve(&self, _: ApprovalRequest) -> ApprovalDecision {
            panic!("test peer is trusted")
        }
    }

    #[async_trait::async_trait(?Send)]
    impl ViewerDelegate for TrustedPeer {
        async fn password(&self, _: &[wire::PasswordKind]) -> Option<Password> {
            panic!("test peer uses its trusted key")
        }
        async fn show_sas(&self, _: &SessionInfo) {}
    }

    async fn pair(details: bool) -> (SecureSession, Arc<SecureSession>) {
        let (host_link, viewer_link) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let host_key = DeviceIdentity::from_seed([1; 32]);
        let viewer_key = DeviceIdentity::from_seed([2; 32]);
        let mut host_peers = MemoryKnownPeers::new();
        let mut viewer_peers = MemoryKnownPeers::new();
        let (host, viewer) = tokio::join!(
            SecureSession::establish(
                host_link,
                Role::Device,
                SessionIdentity {
                    key: &host_key,
                    id: "host",
                    name: "Host"
                },
                ExpectedPeer {
                    id: "viewer",
                    public_key: Some(viewer_key.public_identity())
                },
                &mut host_peers
            ),
            SecureSession::establish(
                viewer_link,
                Role::Controller,
                SessionIdentity {
                    key: &viewer_key,
                    id: "viewer",
                    name: "Viewer"
                },
                ExpectedPeer {
                    id: "host",
                    public_key: Some(host_key.public_identity())
                },
                &mut viewer_peers
            ),
        );
        let (mut host, mut viewer) = (host.unwrap(), viewer.unwrap());
        let mut host_hello = host_hello(&RegistryEncoderFactory);
        advertise_app_view(&mut host_hello);
        host_hello.app_view_input_details = details;
        host_hello
            .capabilities
            .as_mut()
            .unwrap()
            .channels
            .retain(|&channel| channel != wire::ChannelKind::Chat as i32);
        let mut viewer_hello = viewer_hello(&GRANTS);
        viewer_hello.app_view_input_details = true;
        let policy = Arc::new(Mutex::new(AuthPolicy {
            trusted_controllers: vec![viewer_key.public_identity()],
            permissions: GRANTS.into(),
            ..Default::default()
        }));
        let (host_ready, viewer_ready) = tokio::join!(
            host.authenticate_host(host_hello, policy, &TrustedPeer),
            viewer.authenticate_viewer(viewer_hello, &TrustedPeer, &mut viewer_peers),
        );
        assert_eq!(
            host_ready.unwrap().negotiated.app_view_input_details,
            details
        );
        assert_eq!(
            viewer_ready.unwrap().negotiated.app_view_input_details,
            details
        );
        (host, Arc::new(viewer))
    }

    fn features(session: Arc<SecureSession>) -> (Features, FeatureHandle) {
        #[cfg(all(feature = "audio", feature = "recording"))]
        let recording = crate::runtime::recording::RecordingControl::new(&session, false);
        Features::new(
            session,
            Default::default(),
            None,
            None,
            #[cfg(all(feature = "audio", feature = "recording"))]
            recording,
        )
    }

    async fn send_file(
        host: &SecureSession,
        index: u32,
        data: &[u8],
        checksum: Option<blake3::Hash>,
    ) -> (MessageSender, MessageReceiver) {
        let (kind, sender, mut receiver) = host.accept_channel().await.unwrap();
        assert_eq!(kind, ChannelKind::File);
        let Some(Payload::OpenRead(read)) = receiver.recv().await.unwrap().payload else {
            panic!("expected a file request");
        };
        assert_eq!(read.app_view_file_id, 1);
        assert_eq!(read.clipboard_file_index, index);
        let request_id = read.request_id;
        sender
            .send(message(Payload::FileAck(wire::FileAck {
                request_id,
                total_size: 3,
                prefix_checksum: blake3::hash(&[]).as_bytes().to_vec(),
                ..Default::default()
            })))
            .await
            .unwrap();
        sender
            .send_wait(message(Payload::FileChunk(wire::FileChunk {
                request_id,
                offset: 0,
                data: data.to_vec(),
            })))
            .await
            .unwrap();
        if let Some(checksum) = checksum {
            sender
                .send_wait(message(Payload::FileDone(wire::FileDone {
                    request_id,
                    algorithm: wire::ChecksumAlgorithm::Blake3 as i32,
                    checksum: checksum.as_bytes().to_vec(),
                })))
                .await
                .unwrap();
        }
        (sender, receiver)
    }

    fn transfer_error(error: &Error) -> Option<&Error> {
        match error {
            Error::Clipboard(kd_clipboard::Error::Io(error)) => {
                error.get_ref()?.downcast_ref::<Error>()
            }
            _ => None,
        }
    }

    #[tokio::test]
    async fn file_only_grants_cannot_upload_or_take_an_application_drag() {
        let (host, viewer) = pair(true).await;
        for session in [Arc::new(host), viewer] {
            let (_services, files) = features(session.clone());
            session.update_permissions(
                [
                    Permission::View,
                    Permission::Input,
                    Permission::FileRead,
                    Permission::FileWrite,
                ]
                .into_iter()
                .collect(),
            );
            assert_eq!(files.app_view_file_permissions(), (false, false));
        }
    }

    #[tokio::test]
    async fn finishing_a_drag_sends_no_file_message_to_a_legacy_peer() {
        let (host, viewer) = pair(false).await;
        let (_services, client) = features(viewer.clone());
        assert!(matches!(
            client.finish_app_view_files(1).await,
            Err(Error::Unsupported(_))
        ));
        let request = wire::AppViewRequest {
            request_id: 1,
            action: wire::AppViewAction::List as i32,
            ..Default::default()
        };
        viewer
            .control_sender()
            .send(message(Payload::AppViewRequest(request.clone())))
            .await
            .unwrap();
        let received = tokio::time::timeout(Duration::from_secs(3), host.recv_control())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(received.payload, Some(Payload::AppViewRequest(request)));
    }

    #[tokio::test]
    async fn staging_rejects_a_wrong_checksum_after_a_complete_file() {
        tokio::time::timeout(Duration::from_secs(8), async {
            let (host, viewer) = pair(true).await;
            let (_services, client) = features(viewer);
            let offer = super::tests::manifest(vec![wire::AppViewFile {
                name: "report.txt".into(),
                size: 3,
                ..Default::default()
            }]);
            let files = AppViewRemoteFiles::new(&client.context, &offer, false).unwrap();
            let stage = tokio::task::spawn_blocking(move || files.stage());
            let _channel = send_file(&host, 0, b"abc", Some(blake3::hash(b"abd"))).await;
            let error = stage.await.unwrap().unwrap_err();
            assert!(
                matches!(
                    transfer_error(&error),
                    Some(Error::Protocol("invalid deferred file data"))
                ),
                "{error:?}"
            );
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn revoking_read_permission_cancels_staging_mid_selection() {
        tokio::time::timeout(Duration::from_secs(8), async {
            let (host, viewer) = pair(true).await;
            let (_services, client) = features(viewer.clone());
            let offer = super::tests::manifest(
                ["first.txt", "second.txt"]
                    .map(|name| wire::AppViewFile {
                        name: name.into(),
                        size: 3,
                        ..Default::default()
                    })
                    .into(),
            );
            let files = AppViewRemoteFiles::new(&client.context, &offer, false).unwrap();
            let stage = tokio::task::spawn_blocking({
                let files = files.clone();
                move || files.stage()
            });
            let _first = send_file(&host, 0, b"abc", Some(blake3::hash(b"abc"))).await;
            // The second open proves that the first file has already been staged and verified.
            let _second = send_file(&host, 1, b"a", None).await;
            viewer.update_permissions(
                GRANTS
                    .into_iter()
                    .filter(|&p| p != Permission::FileRead)
                    .collect(),
            );
            assert!(!files.available());
            let error = stage.await.unwrap().unwrap_err();
            assert!(
                matches!(transfer_error(&error), Some(Error::PermissionDenied)),
                "{error:?}"
            );
        })
        .await
        .unwrap();
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn host_refuses_uploads_without_each_required_permission() {
        let (host, _viewer) = pair(true).await;
        let host = Arc::new(host);
        let (_services, client) = features(host.clone());
        let mut offer = super::tests::manifest(vec![wire::AppViewFile {
            name: "report.txt".into(),
            size: 3,
            ..Default::default()
        }]);
        offer.id = 2;
        assert!(client.receive_app_file_upload(&offer).is_ok());
        for missing in [
            Permission::View,
            Permission::Input,
            Permission::FileWrite,
            Permission::ClipboardWrite,
        ] {
            host.update_permissions(GRANTS.into_iter().filter(|&p| p != missing).collect());
            assert!(
                matches!(
                    client.receive_app_file_upload(&offer),
                    Err(Error::PermissionDenied)
                ),
                "missing {missing:?}"
            );
        }
        for missing in [Permission::FileRead, Permission::ClipboardRead] {
            host.update_permissions(GRANTS.into_iter().filter(|&p| p != missing).collect());
            assert_eq!(
                client.app_view_file_permissions(),
                (true, false),
                "missing {missing:?}"
            );
        }
    }
}
