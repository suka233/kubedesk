//! Concurrent, bounded resource calls on the authenticated local pipe.

use crate::protocol::{self, Packet};
use async_trait::async_trait;
#[cfg(any(windows, test))]
use kd_assist::annotation::Update;
use serde::{Deserialize, Serialize};
#[cfg(any(windows, test))]
use std::sync::OnceLock;
use std::{
    collections::HashMap,
    io,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::{Semaphore, mpsc, oneshot, watch},
};

#[derive(Debug, Serialize, Deserialize)]
enum Message {
    Request { id: u64, operation: Operation },
    Response { id: u64, error: Option<String> },
}

/// Resource operations; bulk file messages retain their existing protobuf encoding.
#[derive(Debug, Serialize, Deserialize)]
pub enum Operation {
    #[cfg(windows)]
    Workspace(crate::user_workspace::Operation),
    #[cfg(any(windows, test))]
    Annotation(Update),
    #[cfg(windows)]
    AnnotationWindow(kd_assist::annotation::WindowEvent),
    #[cfg(any(windows, test))]
    VoicePermission,
    #[cfg(any(windows, test))]
    VoiceOpen,
    #[cfg(any(windows, test))]
    VoiceCapture {
        id: u64,
    },
    #[cfg(any(windows, test))]
    VoicePlay {
        id: u64,
    },
    #[cfg(any(windows, test))]
    CameraList,
    #[cfg(any(windows, test))]
    CameraOpen {
        device_id: u32,
    },
    #[cfg(any(windows, test))]
    CameraRead {
        id: u64,
    },
    FileOpen {
        root: Option<std::path::PathBuf>,
        read: bool,
        write: bool,
    },
    FileSend {
        id: u64,
    },
    FileReceive {
        id: u64,
    },
    FilePermissions {
        id: u64,
        read: bool,
        write: bool,
    },
    TerminalOpen {
        shell: String,
        rows: u16,
        columns: u16,
    },
    TerminalRead {
        id: u64,
    },
    TerminalWrite {
        id: u64,
    },
    TerminalResize {
        id: u64,
        rows: u16,
        columns: u16,
    },
    TerminalPoll {
        id: u64,
    },
    ClipboardOpen,
    ClipboardRead {
        id: u64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        origin: Option<ClipboardOrigin>,
    },
    ClipboardChanged {
        id: u64,
    },
    ClipboardText {
        id: u64,
    },
    ClipboardHtml {
        id: u64,
    },
    ClipboardImage {
        id: u64,
    },
    ClipboardFromPeer {
        id: u64,
        source: kd_clipboard::ClipboardSource,
    },
    ClipboardFiles {
        id: u64,
        provider: u64,
    },
    ProviderOpen {
        id: u64,
        index: usize,
    },
    ReaderRead {
        id: u64,
    },
    Drop {
        id: u64,
    },
}

/// Clipboard origin filters used during keyboard and mouse sharing.
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub enum ClipboardOrigin {
    External,
    OtherPeer(kd_clipboard::ClipboardSource),
}

#[async_trait]
/// Handles resource calls from the authenticated pipe peer.
pub trait Handler: Send + Sync + 'static {
    /// Processes one call; provider calls may use the peer for reverse reads.
    async fn handle(
        &self,
        peer: Weak<Endpoint>,
        operation: Operation,
        blob: Vec<u8>,
    ) -> io::Result<Vec<u8>>;
}

type Reply = oneshot::Sender<io::Result<Vec<u8>>>;

/// Multiplexes requests and reverse provider callbacks on one local pipe.
pub struct Endpoint {
    outgoing: mpsc::Sender<Packet<Message>>,
    pending: Mutex<HashMap<u64, Reply>>,
    next: AtomicU64,
    stopped: watch::Sender<bool>,
    runtime: tokio::runtime::Handle,
    #[cfg(any(windows, test))]
    annotation_updates: OnceLock<mpsc::Sender<Update>>,
}

/// Reports a retired or absent login resource.
pub fn unavailable() -> io::Error {
    io::Error::new(io::ErrorKind::NotConnected, "unavailable")
}

impl Endpoint {
    /// Starts bounded read/write tasks on an already authenticated connection.
    pub fn start(
        stream: impl AsyncRead + AsyncWrite + Unpin + Send + 'static,
        handler: Arc<dyn Handler>,
    ) -> Arc<Self> {
        let (outgoing, mut messages) = mpsc::channel::<Packet<Message>>(16);
        let endpoint = Arc::new(Self {
            outgoing,
            pending: Mutex::default(),
            next: AtomicU64::new(1),
            stopped: watch::channel(false).0,
            runtime: tokio::runtime::Handle::current(),
            #[cfg(any(windows, test))]
            annotation_updates: OnceLock::new(),
        });
        let (mut reader, mut writer) = tokio::io::split(stream);
        let weak = Arc::downgrade(&endpoint);
        let mut stop = endpoint.stopped.subscribe();
        tokio::spawn(async move {
            loop {
                let result = tokio::select! {
                    biased;
                    _ = async { let _ = stop.wait_for(|v| *v).await; } => break,
                    packet = messages.recv() => match packet {
                        Some(packet) => protocol::write(&mut writer, &packet).await,
                        None => break,
                    }
                };
                if result.is_err() {
                    break;
                }
            }
            if let Some(peer) = weak.upgrade() {
                peer.close();
            }
        });
        let weak = Arc::downgrade(&endpoint);
        let mut stop = endpoint.stopped.subscribe();
        tokio::spawn(async move {
            let slots = Arc::new(Semaphore::new(64));
            let mut tasks = tokio::task::JoinSet::new();
            loop {
                // A frame read is cancelled only when this endpoint is retired.
                let packet = tokio::select! {
                    biased;
                    _ = stop.wait_for(|v| *v) => break,
                    packet = protocol::read::<Message>(&mut reader) => match packet { Ok(packet) => packet, Err(_) => break },
                };
                let Some(peer) = weak.upgrade() else {
                    break;
                };
                match packet.message {
                    Message::Response { id, error } => {
                        if let Some(reply) = peer
                            .pending
                            .lock()
                            .expect("resource replies poisoned")
                            .remove(&id)
                        {
                            let _ = reply.send(error.map_or(Ok(packet.blob), |error| {
                                Err(if error == "unavailable" {
                                    unavailable()
                                } else {
                                    io::Error::other(error)
                                })
                            }));
                        }
                    }
                    Message::Request { id, operation } => {
                        let Ok(permit) = slots.clone().try_acquire_owned() else {
                            peer.close();
                            break;
                        };
                        while tasks.try_join_next().is_some() {}
                        let handler = handler.clone();
                        let weak = weak.clone();
                        tasks.spawn(async move {
                            let _permit = permit;
                            let result = handler.handle(weak, operation, packet.blob).await;
                            let (blob, error) = match result {
                                Ok(blob) => (blob, None),
                                Err(error) => (Vec::new(), Some(error.to_string())),
                            };
                            let _ = peer
                                .outgoing
                                .send(Packet {
                                    message: Message::Response { id, error },
                                    blob,
                                })
                                .await;
                        });
                    }
                }
            }
            tasks.abort_all();
            if let Some(peer) = weak.upgrade() {
                peer.close();
            }
        });
        endpoint
    }

    /// Cancels the pipe and resolves every outstanding call as unavailable.
    pub fn close(&self) {
        self.stopped.send_replace(true);
        for (_, reply) in self
            .pending
            .lock()
            .expect("resource replies poisoned")
            .drain()
        {
            let _ = reply.send(Err(unavailable()));
        }
    }
    /// Whether this endpoint still accepts calls.
    pub fn running(&self) -> bool {
        !*self.stopped.borrow()
    }
    /// Waits until retirement or pipe failure.
    pub async fn closed(&self) {
        let _ = self.stopped.subscribe().wait_for(|v| *v).await;
    }
    /// Exchanges one bounded operation without blocking other pipe requests.
    pub async fn call(&self, operation: Operation, blob: Vec<u8>) -> io::Result<Vec<u8>> {
        if !self.running() {
            return Err(unavailable());
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let (reply, receive) = oneshot::channel();
        {
            let mut pending = self.pending.lock().expect("resource replies poisoned");
            if pending.len() >= 64 {
                return Err(io::Error::new(
                    io::ErrorKind::WouldBlock,
                    "resource queue full",
                ));
            }
            pending.insert(id, reply);
            if !self.running() {
                pending.remove(&id);
                return Err(unavailable());
            }
        }
        struct Pending<'a> {
            endpoint: &'a Endpoint,
            id: u64,
        }
        impl Drop for Pending<'_> {
            fn drop(&mut self) {
                self.endpoint
                    .pending
                    .lock()
                    .expect("resource replies poisoned")
                    .remove(&self.id);
            }
        }
        let _pending = Pending { endpoint: self, id };
        let exchange = async {
            self.outgoing
                .send(Packet {
                    message: Message::Request { id, operation },
                    blob,
                })
                .await
                .map_err(|_| unavailable())?;
            receive.await.map_err(|_| unavailable())?
        };
        let result = tokio::time::timeout(Duration::from_secs(35), exchange)
            .await
            .unwrap_or_else(|_| {
                // Late allocation replies cannot be claimed safely after timeout.
                // Retiring the pipe also retires the supervised worker's job.
                self.close();
                Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "resource call timed out",
                ))
            });
        self.pending
            .lock()
            .expect("resource replies poisoned")
            .remove(&id);
        result
    }
    /// Synchronous adapter for resource threads; never call from an async task.
    pub fn blocking(&self, operation: Operation, blob: Vec<u8>) -> io::Result<Vec<u8>> {
        self.runtime.block_on(self.call(operation, blob))
    }

    /// Queues an update for this login's helper without waiting on the service pool.
    #[cfg(any(windows, test))]
    pub(crate) fn annotation(self: &Arc<Self>, update: Update) -> io::Result<()> {
        if !self.running() {
            return Err(unavailable());
        }
        let queue = self.annotation_updates.get_or_init(|| {
            let (send, mut updates) = mpsc::channel(64);
            let peer = Arc::downgrade(self);
            let mut stopped = self.stopped.subscribe();
            self.runtime.spawn(async move {
                loop {
                    let update = tokio::select! {
                        biased;
                        _ = stopped.wait_for(|stopped| *stopped) => break,
                        update = updates.recv() => update,
                    };
                    let Some((update, peer)) = update.zip(peer.upgrade()) else {
                        break;
                    };
                    // Keep one request in flight so a later stroke cannot overtake cleanup.
                    let cleanup = matches!(&update, Update::Clear | Update::Remove { .. });
                    let start = matches!(&update, Update::Start { .. });
                    if let Err(error) = peer.call(Operation::Annotation(update), Vec::new()).await {
                        let connected = error.kind() != io::ErrorKind::NotConnected;
                        if start || cleanup && connected {
                            tracing::info!(%error, start, cleanup, "annotation helper update failed");
                        } else {
                            tracing::debug!(%error, "annotation helper update failed");
                        }
                        if cleanup && connected {
                            peer.close();
                            break;
                        }
                    }
                }
            });
            send
        });
        match queue.try_send(update) {
            Ok(()) => Ok(()),
            Err(mpsc::error::TrySendError::Closed(_)) => Err(unavailable()),
            Err(mpsc::error::TrySendError::Full(update)) => {
                // Retiring the helper removes its canvas if we cannot deliver cleanup.
                if matches!(update, Update::Clear | Update::Remove { .. }) {
                    tracing::info!("annotation queue full during cleanup; retiring helper");
                    self.close();
                }
                Err(io::Error::new(
                    io::ErrorKind::WouldBlock,
                    "annotation queue full",
                ))
            }
        }
    }

    /// Schedules resource release without blocking a destructor.
    pub fn release(self: &Arc<Self>, id: u64) {
        self.notify(Operation::Drop { id });
    }

    #[cfg(any(windows, test))]
    pub(crate) fn release_media(self: &Arc<Self>, id: u64) {
        let peer = self.clone();
        self.runtime.spawn(async move {
            peer.stop_media(id).await;
        });
    }

    #[cfg(any(windows, test))]
    pub(crate) async fn stop_media(&self, id: u64) {
        if !tokio::time::timeout(
            Duration::from_secs(2),
            self.call(Operation::Drop { id }, Vec::new()),
        )
        .await
        .is_ok_and(|result| result.is_ok())
        {
            // Retire a worker that cannot confirm release of a live device.
            self.close();
        }
    }

    /// Schedules a cleanup operation on the current endpoint.
    pub(crate) fn notify(self: &Arc<Self>, operation: Operation) {
        if self.running() {
            let peer = self.clone();
            self.runtime.spawn(async move {
                let _ = peer.call(operation, Vec::new()).await;
            });
        }
    }
}
impl Drop for Endpoint {
    fn drop(&mut self) {
        self.close();
    }
}

/// Serializes resource metadata inside the existing binary packet envelope.
pub fn encode<T: Serialize>(value: &T) -> io::Result<Vec<u8>> {
    serde_json::to_vec(value).map_err(io::Error::other)
}
/// Decodes bounded metadata supplied by the authenticated local peer.
pub fn decode<T: serde::de::DeserializeOwned>(bytes: &[u8]) -> io::Result<T> {
    serde_json::from_slice(bytes).map_err(io::Error::other)
}

#[cfg(test)]
mod service_sessions;

#[cfg(test)]
mod tests {
    use super::*;

    struct Waiting(tokio::sync::Notify);
    #[async_trait]
    impl Handler for Waiting {
        async fn handle(&self, _: Weak<Endpoint>, _: Operation, _: Vec<u8>) -> io::Result<Vec<u8>> {
            self.0.notify_one();
            std::future::pending().await
        }
    }
    #[tokio::test]
    async fn retiring_an_endpoint_releases_in_flight_and_future_calls() {
        let handler = Arc::new(Waiting(tokio::sync::Notify::new()));
        let (first, second) = tokio::io::duplex(1024);
        let peer = Endpoint::start(first, handler.clone());
        let worker = Endpoint::start(second, handler.clone());
        let pending = peer.clone();
        let call =
            tokio::spawn(async move { pending.call(Operation::ClipboardOpen, Vec::new()).await });
        handler.0.notified().await;
        worker.close();
        let error = tokio::time::timeout(Duration::from_secs(1), call)
            .await
            .unwrap()
            .unwrap()
            .unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::NotConnected);
        assert_eq!(
            peer.call(Operation::ClipboardOpen, Vec::new())
                .await
                .unwrap_err()
                .to_string(),
            "unavailable"
        );
        assert!(peer.pending.lock().unwrap().is_empty());
    }
}
