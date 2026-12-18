//! Resource implementations shared by the user worker and local IPC tests.

use crate::user_rpc::{self, ClipboardOrigin, Endpoint, Operation};
use kd_core::{
    Clipboard, ClipboardContent, ClipboardSnapshot, FileContentProvider, FileDescriptor,
    internal::{
        kd_proto::v1::{Permission, SessionMessage},
        kd_session::{
            self,
            runtime::{
                FileBackend, NativeTerminal, SpawnedTerminal, TerminalBackend, TerminalProcess,
            },
        },
    },
};
use prost::Message;
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    io::{self, Read, Write},
    path::PathBuf,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::sync::{Mutex as AsyncMutex, mpsc, watch};

type Reader = Arc<Mutex<Box<dyn Read + Send>>>;

struct Files {
    outgoing: mpsc::Sender<SessionMessage>,
    incoming: AsyncMutex<mpsc::Receiver<SessionMessage>>,
    handle: kd_fs::ServiceHandle,
    task: tokio::task::JoinHandle<()>,
}
impl Drop for Files {
    fn drop(&mut self) {
        self.task.abort();
    }
}
struct Pty {
    process: Mutex<Box<dyn TerminalProcess>>,
    writer: Arc<Mutex<Box<dyn Write + Send>>>,
    output: AsyncMutex<mpsc::Receiver<Vec<u8>>>,
}
struct Clip {
    clipboard: Arc<dyn Clipboard>,
    events: Mutex<kd_core::ClipboardEvents>,
}
enum Resource {
    Files(Arc<Files>),
    Pty(Arc<Pty>),
    Clipboard(Arc<Clip>),
    Provider(Arc<dyn FileContentProvider>),
    Reader(Reader),
    #[cfg(any(windows, test))]
    Voice(Arc<voice::Device>),
    #[cfg(any(windows, test))]
    Camera(Arc<camera::Device>),
}

#[cfg(any(windows, test))]
mod camera;
#[cfg(any(windows, test))]
mod voice;

/// A bounded registry. Provider-only instances service deferred network callbacks.
pub struct Server {
    resources: Mutex<HashMap<u64, Resource>>,
    next: AtomicU64,
    native: bool,
    clipboard_factory: Arc<dyn Fn() -> kd_core::Result<Arc<dyn Clipboard>> + Send + Sync>,
    #[cfg(any(windows, test))]
    voice: Arc<dyn kd_core::VoiceBackend>,
    #[cfg(any(windows, test))]
    camera: Arc<dyn kd_core::CameraBackend>,
    #[cfg(windows)]
    workspace: crate::user_workspace::Server,
    #[cfg(windows)]
    annotation_worker: Option<(u32, u32)>,
    #[cfg(any(windows, test))]
    annotation: Mutex<Option<Arc<dyn kd_assist::annotation::Overlay>>>,
}
impl Server {
    /// Creates a native worker registry or a provider-only service registry.
    pub fn new(native: bool) -> Arc<Self> {
        Self::with_clipboard(
            native,
            Arc::new(|| {
                kd_clipboard::clipboard()
                    .map(Arc::from)
                    .map_err(|error| kd_core::Error::Io(clip_error(error)))
            }),
        )
    }
    /// Supplies a clipboard factory; tests use this to avoid the system clipboard.
    pub fn with_clipboard(
        native: bool,
        factory: Arc<dyn Fn() -> kd_core::Result<Arc<dyn Clipboard>> + Send + Sync>,
    ) -> Arc<Self> {
        Arc::new(Self {
            resources: Mutex::new(HashMap::new()),
            next: AtomicU64::new(1),
            native,
            clipboard_factory: factory,
            #[cfg(any(windows, test))]
            voice: Arc::new(kd_core::NativeVoice),
            #[cfg(any(windows, test))]
            camera: Arc::new(kd_core::NativeCamera),
            #[cfg(windows)]
            workspace: Default::default(),
            #[cfg(windows)]
            annotation_worker: None,
            #[cfg(any(windows, test))]
            annotation: Mutex::default(),
        })
    }
    #[cfg(test)]
    pub(crate) fn with_annotation(overlay: Arc<dyn kd_assist::annotation::Overlay>) -> Arc<Self> {
        let mut server = Self::new(true);
        Arc::get_mut(&mut server)
            .expect("new user resource registry")
            .annotation = Mutex::new(Some(overlay));
        server
    }

    /// Opens a provider-only registry with a protected journal for one Windows login.
    #[cfg(windows)]
    pub(crate) fn with_workspace_journal(
        journal: kd_core::internal::journal::Journal,
        session: u32,
        pid: u32,
    ) -> Arc<Self> {
        let mut server = Self::new(false);
        let registry = Arc::get_mut(&mut server).expect("new user resource registry");
        registry.workspace.journal = Some(journal);
        registry.annotation_worker = Some((session, pid));
        server
    }
    #[cfg(windows)]
    fn open_annotation(
        peer: Weak<Endpoint>,
    ) -> io::Result<Arc<dyn kd_assist::annotation::Overlay>> {
        let (events, mut reports) = mpsc::channel(64);
        let overlay = kd_assist::annotation::native_overlay_with_window_events(move |event| {
            let _ = events.try_send(event);
        })
        .map_err(io::Error::other)?;
        tokio::spawn(async move {
            while let Some(event) = reports.recv().await {
                let Some(peer) = peer.upgrade().filter(|peer| peer.running()) else {
                    break;
                };
                let _ = peer
                    .call(Operation::AnnotationWindow(event), Vec::new())
                    .await;
            }
        });
        Ok(overlay)
    }
    fn insert(&self, resource: Resource) -> io::Result<u64> {
        let mut resources = self.resources.lock().expect("user resources poisoned");
        if resources.len() >= 128 {
            return Err(io::Error::new(
                io::ErrorKind::WouldBlock,
                "too many user resources",
            ));
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        resources.insert(id, resource);
        Ok(id)
    }
    /// Retains a lazy provider until the peer releases its resource identifier.
    pub fn provider(&self, provider: Arc<dyn FileContentProvider>) -> io::Result<u64> {
        self.insert(Resource::Provider(provider))
    }
    fn files(&self, id: u64) -> io::Result<Arc<Files>> {
        match self
            .resources
            .lock()
            .expect("user resources poisoned")
            .get(&id)
        {
            Some(Resource::Files(value)) => Ok(value.clone()),
            _ => Err(user_rpc::unavailable()),
        }
    }
    fn pty(&self, id: u64) -> io::Result<Arc<Pty>> {
        match self
            .resources
            .lock()
            .expect("user resources poisoned")
            .get(&id)
        {
            Some(Resource::Pty(value)) => Ok(value.clone()),
            _ => Err(user_rpc::unavailable()),
        }
    }
    fn clipboard(&self, id: u64) -> io::Result<Arc<Clip>> {
        match self
            .resources
            .lock()
            .expect("user resources poisoned")
            .get(&id)
        {
            Some(Resource::Clipboard(value)) => Ok(value.clone()),
            _ => Err(user_rpc::unavailable()),
        }
    }
}

async fn blocking<T: Send + 'static>(
    call: impl FnOnce() -> io::Result<T> + Send + 'static,
) -> io::Result<T> {
    tokio::task::spawn_blocking(call)
        .await
        .map_err(io::Error::other)?
}
fn clip_error(error: kd_core::ClipboardError) -> io::Error {
    io::Error::other(error.to_string())
}

#[async_trait::async_trait]
impl user_rpc::Handler for Server {
    async fn handle(
        &self,
        peer: Weak<Endpoint>,
        operation: Operation,
        blob: Vec<u8>,
    ) -> io::Result<Vec<u8>> {
        use Operation::*;
        #[cfg(windows)]
        if let Workspace(operation) = operation {
            return self
                .workspace
                .handle(self.native, peer, operation, blob)
                .await;
        }
        #[cfg(windows)]
        if let AnnotationWindow(event) = operation {
            use kd_assist::annotation::WindowEvent;
            let (session, pid) = self.annotation_worker.ok_or_else(|| {
                io::Error::new(io::ErrorKind::PermissionDenied, "resource direction denied")
            })?;
            match event {
                WindowEvent::Created {
                    display: monitor,
                    hwnd,
                } => {
                    tracing::info!(session, pid, display = %monitor, hwnd, "annotation overlay window created");
                }
                WindowEvent::Failed {
                    display: monitor,
                    error,
                } => {
                    tracing::info!(session, pid, display = %monitor, %error, "annotation overlay window failed");
                }
                WindowEvent::Closed {
                    display: monitor,
                    hwnd,
                } => {
                    tracing::info!(session, pid, display = %monitor, hwnd, "annotation overlay window closed");
                }
            }
            return Ok(Vec::new());
        }
        if !self.native
            && !matches!(
                operation,
                ProviderOpen { .. } | ReaderRead { .. } | Drop { .. }
            )
        {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "resource direction denied",
            ));
        }
        match operation {
            #[cfg(windows)]
            Workspace(_) | AnnotationWindow(_) => unreachable!(),
            #[cfg(any(windows, test))]
            Annotation(update) => {
                use kd_assist::annotation::Update;

                let mut overlay = self.annotation.lock().expect("annotation overlay poisoned");
                if overlay.is_none() && matches!(&update, Update::Start { .. }) {
                    #[cfg(windows)]
                    let native = Self::open_annotation(peer)?;
                    #[cfg(not(windows))]
                    let native =
                        kd_assist::annotation::native_overlay().map_err(io::Error::other)?;
                    *overlay = Some(native);
                }
                if let Some(overlay) = overlay.as_ref() {
                    overlay.apply(update).map_err(io::Error::other)?;
                }
                Ok(Vec::new())
            }
            #[cfg(any(windows, test))]
            VoicePermission => user_rpc::encode(
                &self
                    .voice
                    .microphone_permission()
                    .await
                    .map_err(voice::local_error)?,
            ),
            #[cfg(any(windows, test))]
            VoiceOpen => {
                let io = self.voice.open().await.map_err(voice::local_error)?;
                user_rpc::encode(&self.insert(Resource::Voice(Arc::new(voice::Device::new(io))))?)
            }
            #[cfg(any(windows, test))]
            VoiceCapture { id } => self.voice_device(id)?.read().await,
            #[cfg(any(windows, test))]
            VoicePlay { id } => self.voice_device(id)?.play(&blob),
            #[cfg(any(windows, test))]
            CameraList => user_rpc::encode(&self.camera.list().await.map_err(camera::local_error)?),
            #[cfg(any(windows, test))]
            CameraOpen { device_id } => {
                let capture = self
                    .camera
                    .open(device_id)
                    .await
                    .map_err(camera::local_error)?;
                user_rpc::encode(
                    &self.insert(Resource::Camera(Arc::new(camera::Device::new(capture))))?,
                )
            }
            #[cfg(any(windows, test))]
            CameraRead { id } => self.camera_device(id)?.read().await,
            FileOpen { root, read, write } => {
                let root = root
                    .or_else(|| std::env::var_os("USERPROFILE").map(std::path::PathBuf::from))
                    .ok_or_else(user_rpc::unavailable)?;
                if !root.is_absolute() {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "file root must be absolute",
                    ));
                }
                let service = kd_fs::FileService::new(kd_fs::ServiceOptions {
                    root: Some(root),
                    allow_file_access: false,
                })
                .map_err(io::Error::other)?;
                let handle = service.handle();
                handle.set_permissions(read, write);
                let (application, channel) = kd_fs::message_channel(4);
                let task = tokio::spawn(async move {
                    let _ = service.run(application).await;
                });
                user_rpc::encode(&self.insert(Resource::Files(Arc::new(Files {
                    outgoing: channel.outgoing,
                    incoming: AsyncMutex::new(channel.incoming),
                    handle,
                    task,
                })))?)
            }
            FileSend { id } => {
                let files = self.files(id)?;
                files
                    .outgoing
                    .send(SessionMessage::decode(blob.as_slice()).map_err(io::Error::other)?)
                    .await
                    .map_err(|_| user_rpc::unavailable())?;
                Ok(Vec::new())
            }
            FileReceive { id } => {
                let files = self.files(id)?;
                let mut incoming = files.incoming.lock().await;
                match tokio::time::timeout(Duration::from_millis(250), incoming.recv()).await {
                    Ok(Some(message)) => Ok(message.encode_to_vec()),
                    Ok(None) => Err(user_rpc::unavailable()),
                    Err(_) => Ok(Vec::new()),
                }
            }
            FilePermissions { id, read, write } => {
                self.files(id)?.handle.set_permissions(read, write);
                Ok(Vec::new())
            }
            TerminalOpen {
                shell,
                rows,
                columns,
            } => {
                if rows == 0 || columns == 0 || shell.len() > 4096 || shell.contains('\0') {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "invalid terminal options",
                    ));
                }
                let spawned = blocking(move || NativeTerminal.spawn(&shell, rows, columns)).await?;
                let (tx, output) = mpsc::channel(4);
                tokio::task::spawn_blocking(move || {
                    let mut reader = spawned.reader;
                    let mut bytes = [0; 8192];
                    let mut forward = true;
                    while let Ok(n) = reader.read(&mut bytes) {
                        if n == 0 {
                            break;
                        }
                        // Keep draining during ClosePseudoConsole, even after cancellation.
                        if forward && tx.blocking_send(bytes[..n].to_vec()).is_err() {
                            forward = false;
                        }
                    }
                });
                user_rpc::encode(&self.insert(Resource::Pty(Arc::new(Pty {
                    process: Mutex::new(spawned.process),
                    writer: Arc::new(Mutex::new(spawned.writer)),
                    output: AsyncMutex::new(output),
                })))?)
            }
            TerminalRead { id } => {
                let pty = self.pty(id)?;
                let mut output = pty.output.lock().await;
                match tokio::time::timeout(Duration::from_secs(1), output.recv()).await {
                    Ok(Some(mut bytes)) => {
                        bytes.insert(0, 1);
                        Ok(bytes)
                    }
                    Ok(None) => Ok(vec![0]),
                    Err(_) => Ok(Vec::new()),
                }
            }
            TerminalWrite { id } => {
                if blob.len() > 65536 {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "terminal input too large",
                    ));
                }
                let writer = self.pty(id)?.writer.clone();
                blocking(move || {
                    let mut writer = writer.lock().expect("terminal input poisoned");
                    writer.write_all(&blob)?;
                    writer.flush()
                })
                .await?;
                Ok(Vec::new())
            }
            TerminalResize { id, rows, columns } => {
                if rows == 0 || columns == 0 {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "invalid terminal grid",
                    ));
                }
                let pty = self.pty(id)?;
                blocking(move || {
                    pty.process
                        .lock()
                        .expect("terminal process poisoned")
                        .resize(rows, columns)
                })
                .await?;
                Ok(Vec::new())
            }
            TerminalPoll { id } => {
                let pty = self.pty(id)?;
                let status = blocking(move || {
                    pty.process
                        .lock()
                        .expect("terminal process poisoned")
                        .poll_exit()
                })
                .await?;
                user_rpc::encode(&status)
            }
            ClipboardOpen => {
                let factory = self.clipboard_factory.clone();
                let clipboard = blocking(move || factory().map_err(io::Error::other)).await?;
                let watching = clipboard.clone();
                let events = blocking(move || watching.watch().map_err(clip_error)).await?;
                user_rpc::encode(&self.insert(Resource::Clipboard(Arc::new(Clip {
                    clipboard,
                    events: Mutex::new(events),
                })))?)
            }
            ClipboardChanged { id } => {
                let clip = self.clipboard(id)?;
                let events = clip.events.lock().expect("clipboard events poisoned");
                let mut sequence = None;
                while let Ok(event) = events.try_recv() {
                    sequence = Some(event.sequence);
                }
                user_rpc::encode(&sequence)
            }
            ClipboardRead { id, origin } => {
                let clip = self.clipboard(id)?;
                let snapshot = blocking(move || {
                    match origin {
                        None => clip.clipboard.read().map(Some),
                        Some(ClipboardOrigin::External) => clip.clipboard.read_external_change(),
                        Some(ClipboardOrigin::OtherPeer(source)) => {
                            clip.clipboard.read_from_other_peer(source)
                        }
                    }
                    .map_err(clip_error)
                })
                .await?;
                let Some(snapshot) = snapshot else {
                    return user_rpc::encode(&Option::<Snapshot>::None);
                };
                let provider = snapshot
                    .file_provider
                    .map(|provider| self.provider(provider))
                    .transpose()?;
                let contents = snapshot.contents.into_iter().map(Content::from).collect();
                user_rpc::encode(&Snapshot {
                    sequence: snapshot.sequence,
                    contents,
                    provider,
                })
            }
            ClipboardFromPeer { id, source } => {
                let clip = self.clipboard(id)?;
                let content = ClipboardContent::from(user_rpc::decode::<Content>(&blob)?);
                blocking(move || {
                    clip.clipboard
                        .write_from_peer(content, source)
                        .map_err(clip_error)
                })
                .await?;
                Ok(Vec::new())
            }
            ClipboardText { id } | ClipboardHtml { id } | ClipboardImage { id } => {
                let clip = self.clipboard(id)?;
                blocking(move || match operation {
                    ClipboardText { .. } => clip
                        .clipboard
                        .write_text(&user_rpc::decode::<String>(&blob)?)
                        .map_err(clip_error),
                    ClipboardHtml { .. } => {
                        let (html, alt): (String, String) = user_rpc::decode(&blob)?;
                        clip.clipboard.write_html(&html, &alt).map_err(clip_error)
                    }
                    ClipboardImage { .. } => clip.clipboard.write_image(&blob).map_err(clip_error),
                    _ => unreachable!(),
                })
                .await?;
                Ok(Vec::new())
            }
            ClipboardFiles { id, provider } => {
                let clip = self.clipboard(id)?;
                let descriptors: Vec<FileDescriptor> = user_rpc::decode(&blob)?;
                let peer = peer.upgrade().ok_or_else(user_rpc::unavailable)?;
                let provider = Arc::new(RemoteProvider { peer, id: provider });
                blocking(move || {
                    clip.clipboard
                        .write_files_deferred(descriptors, provider)
                        .map_err(clip_error)
                })
                .await?;
                Ok(Vec::new())
            }
            ProviderOpen { id, index } => {
                let provider = match self
                    .resources
                    .lock()
                    .expect("user resources poisoned")
                    .get(&id)
                {
                    Some(Resource::Provider(provider)) => provider.clone(),
                    _ => return Err(user_rpc::unavailable()),
                };
                let reader = blocking(move || provider.open(index)).await?;
                user_rpc::encode(&self.insert(Resource::Reader(Arc::new(Mutex::new(reader))))?)
            }
            ReaderRead { id } => {
                let reader = match self
                    .resources
                    .lock()
                    .expect("user resources poisoned")
                    .get(&id)
                {
                    Some(Resource::Reader(reader)) => reader.clone(),
                    _ => return Err(user_rpc::unavailable()),
                };
                blocking(move || {
                    let mut bytes = vec![0; kd_fs::CHUNK_SIZE + 1];
                    let n = reader
                        .lock()
                        .expect("provider reader poisoned")
                        .read(&mut bytes[1..])?;
                    bytes[0] = u8::from(n != 0);
                    bytes.truncate(n + 1);
                    Ok(bytes)
                })
                .await
            }
            Drop { id } => {
                let resource = self
                    .resources
                    .lock()
                    .expect("user resources poisoned")
                    .remove(&id);
                #[cfg(any(windows, test))]
                if let Some(Resource::Camera(device)) = resource {
                    device.stop().await;
                    return Ok(Vec::new());
                }
                // Native PTY/COM teardown can block; never hold the registry lock.
                blocking(move || {
                    #[cfg(any(windows, test))]
                    if let Some(Resource::Voice(device)) = &resource {
                        device.stop();
                    }
                    drop(resource);
                    Ok(())
                })
                .await?;
                Ok(Vec::new())
            }
        }
    }
}

#[derive(Serialize, Deserialize)]
enum Content {
    Text(String),
    Html { html: String, alt_text: String },
    Image(Vec<u8>),
    Files(Vec<FileDescriptor>),
}
impl From<ClipboardContent> for Content {
    fn from(value: ClipboardContent) -> Self {
        match value {
            ClipboardContent::Text(v) => Self::Text(v),
            ClipboardContent::Html { html, alt_text } => Self::Html { html, alt_text },
            ClipboardContent::Image(v) => Self::Image(v),
            ClipboardContent::Files(v) => Self::Files(v),
        }
    }
}
impl From<Content> for ClipboardContent {
    fn from(value: Content) -> Self {
        match value {
            Content::Text(v) => Self::Text(v),
            Content::Html { html, alt_text } => Self::Html { html, alt_text },
            Content::Image(v) => Self::Image(v),
            Content::Files(v) => Self::Files(v),
        }
    }
}
#[derive(Serialize, Deserialize)]
struct Snapshot {
    sequence: u64,
    contents: Vec<Content>,
    provider: Option<u64>,
}

/// Reads indexed files from the login's original provider.
pub struct RemoteProvider {
    /// The fixed worker or reverse callback connection.
    pub peer: Arc<Endpoint>,
    /// Provider identifier on that connection.
    pub id: u64,
}
impl FileContentProvider for RemoteProvider {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let id = user_rpc::decode(
            &self
                .peer
                .blocking(Operation::ProviderOpen { id: self.id, index }, Vec::new())?,
        )?;
        Ok(Box::new(RemoteReader::new(self.peer.clone(), id, false)))
    }
}
impl Drop for RemoteProvider {
    fn drop(&mut self) {
        self.peer.release(self.id);
    }
}
/// Streams bounded binary chunks from a provider or PTY.
pub struct RemoteReader {
    peer: Arc<Endpoint>,
    id: u64,
    terminal: bool,
    bytes: io::Cursor<Vec<u8>>,
    eof: bool,
}
impl RemoteReader {
    /// Creates a reader, retaining the resource for the caller's lifetime.
    pub fn new(peer: Arc<Endpoint>, id: u64, terminal: bool) -> Self {
        Self {
            peer,
            id,
            terminal,
            bytes: io::Cursor::new(Vec::new()),
            eof: false,
        }
    }
}
impl Read for RemoteReader {
    fn read(&mut self, output: &mut [u8]) -> io::Result<usize> {
        if output.is_empty() {
            return Ok(0);
        }
        loop {
            let n = self.bytes.read(output)?;
            if n != 0 || self.eof {
                return Ok(n);
            }
            let op = if self.terminal {
                Operation::TerminalRead { id: self.id }
            } else {
                Operation::ReaderRead { id: self.id }
            };
            let bytes = self.peer.blocking(op, Vec::new())?;
            match bytes.split_first() {
                None => continue,
                Some((0, [])) => self.eof = true,
                Some((1, tail)) => self.bytes = io::Cursor::new(tail.to_vec()),
                _ => return Err(io::Error::other("invalid resource read")),
            }
        }
    }
}
impl Drop for RemoteReader {
    fn drop(&mut self) {
        if !self.terminal {
            self.peer.release(self.id);
        }
    }
}

/// Clipboard proxy pinned to one login-user worker.
pub struct RemoteClipboard {
    /// The fixed login-user connection.
    pub peer: Arc<Endpoint>,
    /// Reverse providers for delayed local desktop paste.
    pub server: Arc<Server>,
    /// Clipboard identifier in that worker.
    pub id: u64,
    sharing: bool,
}
impl RemoteClipboard {
    /// Opens a remote clipboard using the authenticated login worker.
    pub fn open(peer: Arc<Endpoint>, server: Arc<Server>) -> io::Result<Arc<dyn Clipboard>> {
        Self::open_proxy(peer, server, false)
    }

    /// Opens a clipboard that preserves the origin of content shared with a peer.
    pub fn open_sharing(
        peer: Arc<Endpoint>,
        server: Arc<Server>,
    ) -> io::Result<Arc<dyn Clipboard>> {
        Self::open_proxy(peer, server, true)
    }

    fn open_proxy(
        peer: Arc<Endpoint>,
        server: Arc<Server>,
        sharing: bool,
    ) -> io::Result<Arc<dyn Clipboard>> {
        let id = user_rpc::decode(&peer.blocking(Operation::ClipboardOpen, Vec::new())?)?;
        Ok(Arc::new(Self {
            peer,
            server,
            id,
            sharing,
        }))
    }

    fn call(&self, operation: Operation, bytes: Vec<u8>) -> kd_clipboard::Result<Vec<u8>> {
        self.peer
            .blocking(operation, bytes)
            .map_err(kd_core::ClipboardError::Io)
    }

    fn read_origin(
        &self,
        origin: Option<ClipboardOrigin>,
    ) -> kd_clipboard::Result<Option<ClipboardSnapshot>> {
        let snapshot: Option<Snapshot> = user_rpc::decode(&self.call(
            Operation::ClipboardRead {
                id: self.id,
                origin,
            },
            Vec::new(),
        )?)?;
        Ok(snapshot.map(|snapshot| ClipboardSnapshot {
            sequence: snapshot.sequence,
            contents: snapshot
                .contents
                .into_iter()
                .map(ClipboardContent::from)
                .collect(),
            file_provider: snapshot.provider.map(|id| {
                Arc::new(RemoteProvider {
                    peer: self.peer.clone(),
                    id,
                }) as Arc<dyn FileContentProvider>
            }),
        }))
    }
}
impl Clipboard for RemoteClipboard {
    fn read(&self) -> kd_clipboard::Result<ClipboardSnapshot> {
        self.read_origin(None)?
            .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData).into())
    }
    fn read_external_change(&self) -> kd_clipboard::Result<Option<ClipboardSnapshot>> {
        if self.sharing {
            self.read_origin(Some(ClipboardOrigin::External))
        } else {
            self.read().map(Some)
        }
    }
    fn read_from_other_peer(
        &self,
        source: kd_clipboard::ClipboardSource,
    ) -> kd_clipboard::Result<Option<ClipboardSnapshot>> {
        if self.sharing {
            self.read_origin(Some(ClipboardOrigin::OtherPeer(source)))
        } else {
            Ok(None)
        }
    }
    fn write_from_peer(
        &self,
        content: ClipboardContent,
        source: kd_clipboard::ClipboardSource,
    ) -> kd_clipboard::Result<()> {
        if !self.sharing {
            return match content {
                ClipboardContent::Text(text) => self.write_text(&text),
                ClipboardContent::Html { html, alt_text } => self.write_html(&html, &alt_text),
                ClipboardContent::Image(png) => self.write_image(&png),
                ClipboardContent::Files(_) => Err(kd_clipboard::Error::Invalid(
                    "use write_files_deferred for files".into(),
                )),
            };
        }
        self.call(
            Operation::ClipboardFromPeer {
                id: self.id,
                source,
            },
            user_rpc::encode(&Content::from(content))?,
        )?;
        Ok(())
    }
    fn write_text(&self, text: &str) -> kd_clipboard::Result<()> {
        self.call(
            Operation::ClipboardText { id: self.id },
            user_rpc::encode(&text)?,
        )?;
        Ok(())
    }
    fn write_html(&self, html: &str, alt_text: &str) -> kd_clipboard::Result<()> {
        self.call(
            Operation::ClipboardHtml { id: self.id },
            user_rpc::encode(&(html, alt_text))?,
        )?;
        Ok(())
    }
    fn write_image(&self, png: &[u8]) -> kd_clipboard::Result<()> {
        self.call(Operation::ClipboardImage { id: self.id }, png.to_vec())?;
        Ok(())
    }
    fn write_files_deferred(
        &self,
        descriptors: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> kd_clipboard::Result<()> {
        kd_clipboard::validate_files(&descriptors)?;
        let id = self.server.provider(provider)?;
        if let Err(error) = self.call(
            Operation::ClipboardFiles {
                id: self.id,
                provider: id,
            },
            user_rpc::encode(&descriptors)?,
        ) {
            self.server
                .resources
                .lock()
                .expect("user resources poisoned")
                .remove(&id);
            return Err(error);
        }
        Ok(())
    }
    fn watch(&self) -> kd_clipboard::Result<kd_core::ClipboardEvents> {
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        let peer = self.peer.clone();
        let id = self.id;
        std::thread::Builder::new()
            .name("user.clipboard".into())
            .spawn(move || {
                while peer.running() {
                    let Ok(bytes) = peer.blocking(Operation::ClipboardChanged { id }, Vec::new())
                    else {
                        break;
                    };
                    let Ok(sequence) = user_rpc::decode::<Option<u64>>(&bytes) else {
                        break;
                    };
                    if let Some(sequence) = sequence {
                        match tx.try_send(kd_core::ClipboardEvent { sequence }) {
                            Ok(()) | Err(std::sync::mpsc::TrySendError::Full(_)) => {}
                            Err(std::sync::mpsc::TrySendError::Disconnected(_)) => break,
                        }
                    }
                    std::thread::sleep(Duration::from_millis(100));
                }
            })?;
        Ok(rx)
    }
}
impl Drop for RemoteClipboard {
    fn drop(&mut self) {
        self.peer.release(self.id);
    }
}

/// Resource adapters that can never migrate to another login's worker.
pub struct BoundResources {
    /// The fixed login-user connection.
    pub peer: Arc<Endpoint>,
}

struct RemoteResource {
    peer: Arc<Endpoint>,
    id: u64,
}
impl Drop for RemoteResource {
    fn drop(&mut self) {
        self.peer.release(self.id);
    }
}

#[async_trait::async_trait]
impl FileBackend for BoundResources {
    async fn run(
        &self,
        root: Option<PathBuf>,
        mut grants: watch::Receiver<Vec<Permission>>,
        mut channel: kd_fs::MessageChannel,
    ) -> kd_session::Result<()> {
        let peer = self.peer.clone();
        let initial = grants.borrow_and_update().clone();
        let opening = peer.clone();
        // A cancelled stream must still release an allocation whose reply is
        // in flight. Detached task outputs drop this guard if nobody awaits it.
        let resource = tokio::spawn(async move {
            let id = user_rpc::decode(
                &opening
                    .call(
                        Operation::FileOpen {
                            root,
                            read: initial.contains(&Permission::FileRead),
                            write: initial.contains(&Permission::FileWrite),
                        },
                        Vec::new(),
                    )
                    .await?,
            )?;
            Ok::<_, kd_session::Error>(RemoteResource { peer: opening, id })
        })
        .await
        .map_err(|_| kd_session::Error::Closed)??;
        let id = resource.id;
        let _resource = resource;
        let sending = async {
            loop {
                let message = channel
                    .incoming
                    .recv()
                    .await
                    .ok_or(kd_session::Error::Closed)?;
                peer.call(Operation::FileSend { id }, message.encode_to_vec())
                    .await?;
            }
            #[allow(unreachable_code)]
            Ok::<_, kd_session::Error>(())
        };
        let receiving = async {
            loop {
                let blob = peer.call(Operation::FileReceive { id }, Vec::new()).await?;
                if !blob.is_empty() {
                    channel
                        .outgoing
                        .send(
                            kd_core::internal::kd_proto::v1::SessionMessage::decode(
                                blob.as_slice(),
                            )
                            .map_err(io::Error::other)?,
                        )
                        .await
                        .map_err(|_| kd_session::Error::Closed)?;
                }
            }
            #[allow(unreachable_code)]
            Ok::<_, kd_session::Error>(())
        };
        let permissions = async {
            loop {
                grants
                    .changed()
                    .await
                    .map_err(|_| kd_session::Error::Closed)?;
                let values = grants.borrow_and_update().clone();
                peer.call(
                    Operation::FilePermissions {
                        id,
                        read: values.contains(&Permission::FileRead),
                        write: values.contains(&Permission::FileWrite),
                    },
                    Vec::new(),
                )
                .await?;
            }
            #[allow(unreachable_code)]
            Ok::<_, kd_session::Error>(())
        };
        tokio::select! { result = sending => result, result = receiving => result, result = permissions => result }
    }
}

struct PtyProcess {
    resource: RemoteResource,
}
impl TerminalProcess for PtyProcess {
    fn poll_exit(&mut self) -> io::Result<Option<i32>> {
        user_rpc::decode(&self.resource.peer.blocking(
            Operation::TerminalPoll {
                id: self.resource.id,
            },
            Vec::new(),
        )?)
    }
    fn resize(&self, rows: u16, columns: u16) -> io::Result<()> {
        self.resource
            .peer
            .blocking(
                Operation::TerminalResize {
                    id: self.resource.id,
                    rows,
                    columns,
                },
                Vec::new(),
            )
            .map(|_| ())
    }
}
struct PtyWriter {
    peer: Arc<Endpoint>,
    id: u64,
}
impl Write for PtyWriter {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let size = bytes.len().min(65536);
        self.peer.blocking(
            Operation::TerminalWrite { id: self.id },
            bytes[..size].to_vec(),
        )?;
        Ok(size)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
impl TerminalBackend for BoundResources {
    fn spawn(&self, shell: &str, rows: u16, columns: u16) -> io::Result<SpawnedTerminal> {
        let peer = self.peer.clone();
        let id = user_rpc::decode(&peer.blocking(
            Operation::TerminalOpen {
                shell: shell.into(),
                rows,
                columns,
            },
            Vec::new(),
        )?)?;
        Ok(SpawnedTerminal {
            process: Box::new(PtyProcess {
                resource: RemoteResource {
                    peer: peer.clone(),
                    id,
                },
            }),
            reader: Box::new(crate::user_resources::RemoteReader::new(
                peer.clone(),
                id,
                true,
            )),
            writer: Box::new(PtyWriter { peer, id }),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Opening {
        started: tokio::sync::Notify,
        finish: tokio::sync::Notify,
        released: tokio::sync::Notify,
    }
    #[async_trait::async_trait]
    impl user_rpc::Handler for Opening {
        async fn handle(
            &self,
            _: Weak<Endpoint>,
            operation: Operation,
            _: Vec<u8>,
        ) -> io::Result<Vec<u8>> {
            match operation {
                Operation::FileOpen { .. } => {
                    self.started.notify_one();
                    self.finish.notified().await;
                    user_rpc::encode(&1u64)
                }
                Operation::Drop { id: 1 } => {
                    self.released.notify_one();
                    Ok(Vec::new())
                }
                _ => Err(io::Error::other("unexpected resource operation")),
            }
        }
    }
    #[tokio::test]
    async fn cancelled_file_open_releases_the_late_resource_reply() {
        let worker = Arc::new(Opening::default());
        let (service, child) = tokio::io::duplex(1024);
        let peer = Endpoint::start(service, Server::new(false));
        let child = Endpoint::start(child, worker.clone());
        let backend = BoundResources { peer: peer.clone() };
        let (_permissions, grants) = watch::channel(vec![Permission::FileRead]);
        let (_controller, channel) = kd_fs::message_channel(4);
        let task = tokio::spawn(async move { backend.run(None, grants, channel).await });
        worker.started.notified().await;
        task.abort();
        assert!(task.await.unwrap_err().is_cancelled());
        worker.finish.notify_one();
        tokio::time::timeout(Duration::from_secs(5), worker.released.notified())
            .await
            .unwrap();
        peer.close();
        child.close();
    }
}
