//! One snapshot per entry. Copied files use the existing deferred clipboard protocol.

use std::{
    sync::{
        Arc, Weak,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use kd_clipboard::{Clipboard, ClipboardContent, ClipboardSnapshot};
use kd_proto::v1::{
    self as wire, ClipboardFormat as Format, clipboard_data::Content, session_message::Payload,
};
use kd_session::{
    Error, SecureSession,
    core::ChannelKind,
    runtime::{Channel, MessageReceiver, MessageSender},
};
use tokio::sync::{OnceCell, Semaphore, mpsc, watch};

use super::Network;

type Result<T> = kd_session::Result<T>;
const MAX_SNAPSHOT: usize = kd_proto::MAX_MESSAGE_SIZE - 4096;
const CLIPBOARD_TIMEOUT: Duration = Duration::from_secs(5);
#[derive(Clone)]
pub(super) enum System {
    Native(Arc<OnceCell<Arc<dyn Clipboard>>>),
    User(kd_session::runtime::ClipboardFactory),
}

impl Default for System {
    fn default() -> Self {
        Self::Native(Default::default())
    }
}

async fn backend(system: &System) -> Result<Arc<dyn Clipboard>> {
    let System::Native(system) = system else {
        let System::User(factory) = system else {
            unreachable!()
        };
        let factory = factory.clone();
        return tokio::task::spawn_blocking(move || factory())
            .await
            .map_err(|_| Error::Closed)?
            .map_err(|_| Error::Unavailable);
    };
    system
        .get_or_try_init(|| async {
            let native = tokio::task::spawn_blocking(kd_clipboard::clipboard)
                .await
                .map_err(|_| Error::Closed)??;
            Ok::<Arc<dyn Clipboard>, Error>(Arc::from(native))
        })
        .await
        .cloned()
}

pub(super) struct Offer {
    pub(super) wire: wire::ClipboardOffer,
    send: MessageSender,
    receive: MessageReceiver,
}

pub(super) struct State {
    session: Weak<SecureSession>,
    outgoing: AtomicU64,
    incoming: AtomicU64,
    closed: watch::Sender<bool>,
    channels: Arc<Semaphore>,
    #[cfg(feature = "files")]
    files: std::sync::Mutex<Option<Files>>,
}

pub(super) struct Sharing(pub(super) Arc<State>);

impl Sharing {
    pub(super) fn new(session: &Arc<SecureSession>) -> Self {
        Self(Arc::new(State {
            session: Arc::downgrade(session),
            outgoing: AtomicU64::new(0),
            incoming: AtomicU64::new(0),
            closed: watch::channel(false).0,
            channels: Arc::new(Semaphore::new(4)),
            #[cfg(feature = "files")]
            files: Default::default(),
        }))
    }
}

impl Drop for Sharing {
    fn drop(&mut self) {
        self.0.closed.send_replace(true);
    }
}

impl State {
    fn alive(&self) -> Result<()> {
        if *self.closed.borrow() {
            Err(Error::PermissionDenied)
        } else {
            Ok(())
        }
    }

    pub(super) fn cancel_transfer(&self) {
        self.outgoing.store(0, Ordering::Release);
        self.incoming.store(0, Ordering::Release);
    }

    pub(super) fn start(self: &Arc<Self>, system: System, sequence: u64, files: bool) {
        self.outgoing.store(sequence, Ordering::Release);
        let state = self.clone();
        tokio::spawn(async move {
            let send = state.send_snapshot(system, sequence, files);
            if let Ok(Err(error)) = tokio::time::timeout(CLIPBOARD_TIMEOUT, send).await {
                tracing::debug!(%error, "could not send sharing clipboard snapshot");
            }
        });
    }

    async fn send_snapshot(&self, system: System, sequence: u64, files: bool) -> Result<()> {
        let session = self.session.upgrade().ok_or(Error::Closed)?;
        let clipboard = backend(&system).await?;
        let snapshot = tokio::task::spawn_blocking(move || {
            if let Some(snapshot) = clipboard.read_external_change()? {
                Ok(Some(snapshot))
            } else {
                clipboard.read_from_other_peer(session_key(&session))
            }
        });
        let Some(snapshot) = snapshot.await.map_err(|_| Error::Closed)?? else {
            return Ok(());
        };
        self.alive()?;
        if self.outgoing.load(Ordering::Acquire) != sequence {
            return Err(Error::PermissionDenied);
        }
        let session = self.session.upgrade().ok_or(Error::Closed)?;
        let formats = snapshot
            .contents
            .iter()
            .filter_map(|item| match item {
                ClipboardContent::Text(text) if text.len() <= MAX_SNAPSHOT => {
                    Some(Format::Text as i32)
                }
                ClipboardContent::Html { html, alt_text }
                    if html.len() + alt_text.len() <= MAX_SNAPSHOT =>
                {
                    Some(Format::Html as i32)
                }
                ClipboardContent::Image(png) if png.len() <= MAX_SNAPSHOT => {
                    Some(Format::Png as i32)
                }
                _ => None,
            })
            .collect();
        let mut offer = wire::ClipboardOffer {
            sequence,
            formats,
            files: Vec::new(),
        };
        if files {
            self.offer_files(&snapshot, &mut offer)?;
        }
        if offer.formats.is_empty() {
            return Ok(());
        }
        let (send, mut receive) = session.open_channel(ChannelKind::Clipboard).await?;
        if self.outgoing.load(Ordering::Acquire) != sequence {
            return Err(Error::PermissionDenied);
        }
        let formats = offer.formats.clone();
        send.send(super::crate_message(Payload::ClipboardOffer(offer)))
            .await?;
        if formats == [Format::Files as i32] {
            return send.finish().await;
        }
        let Some(Payload::ClipboardRequest(request)) = receive.recv().await?.payload else {
            return Ok(());
        };
        self.alive()?;
        if request.sequence != sequence
            || !formats.contains(&request.format)
            || self.outgoing.load(Ordering::Acquire) != sequence
        {
            return Err(Error::PermissionDenied);
        }
        if let Some((bytes, alt_text)) =
            snapshot
                .contents
                .into_iter()
                .find_map(|item| match (item, request.format()) {
                    (ClipboardContent::Text(text), Format::Text) => {
                        Some((text.into_bytes(), String::new()))
                    }
                    (ClipboardContent::Html { html, alt_text }, Format::Html) => {
                        Some((html.into_bytes(), alt_text))
                    }
                    (ClipboardContent::Image(png), Format::Png) => Some((png, String::new())),
                    _ => None,
                })
        {
            send.send_wait(super::crate_message(Payload::ClipboardData(
                wire::ClipboardData {
                    sequence,
                    format: request.format,
                    content: Some(Content::Data(bytes)),
                    alt_text,
                },
            )))
            .await?;
        }
        send.finish().await
    }

    pub(super) fn channel(
        self: &Arc<Self>,
        channel: Channel,
        events: mpsc::Sender<Network>,
        serial: u64,
    ) {
        let Ok(permit) = self.channels.clone().try_acquire_owned() else {
            return;
        };
        let state = self.clone();
        tokio::spawn(async move {
            let _permit = permit;
            let (kind, send, mut receive) = channel;
            match kind {
                ChannelKind::Clipboard => {
                    let message = tokio::time::timeout(CLIPBOARD_TIMEOUT, receive.recv()).await;
                    if let Ok(Ok(wire::SessionMessage {
                        payload: Some(Payload::ClipboardOffer(offer)),
                    })) = message
                    {
                        let _ = events.try_send(Network::Clipboard(
                            serial,
                            Offer {
                                wire: offer,
                                send,
                                receive,
                            },
                        ));
                    }
                }
                #[cfg(feature = "files")]
                ChannelKind::File => {
                    let _ = state.serve_file(send, receive).await;
                }
                _ => {}
            }
            #[cfg(not(feature = "files"))]
            let _ = state;
        });
    }

    pub(super) fn accept(self: &Arc<Self>, system: System, offer: Offer, files: bool) {
        self.incoming.store(offer.wire.sequence, Ordering::Release);
        let state = self.clone();
        tokio::spawn(async move {
            if let Ok(Err(error)) =
                tokio::time::timeout(CLIPBOARD_TIMEOUT, state.apply(system, offer, files)).await
            {
                tracing::debug!(%error, "could not apply sharing clipboard snapshot");
            }
        });
    }

    fn check_incoming(&self, sequence: u64) -> Result<()> {
        self.alive()?;
        if self.incoming.load(Ordering::Acquire) != sequence {
            return Err(Error::PermissionDenied);
        }
        Ok(())
    }

    async fn apply(self: Arc<Self>, system: System, offer: Offer, files: bool) -> Result<()> {
        let Offer {
            wire: offer,
            send,
            mut receive,
        } = offer;
        let sequence = offer.sequence;
        self.check_incoming(sequence)?;
        if offer.formats.len() > 4 || offer.files.len() > 4096 {
            return Err(Error::Protocol("invalid clipboard offer"));
        }
        let clipboard = backend(&system).await?;
        if files && offer.formats.contains(&(Format::Files as i32)) {
            #[cfg(feature = "files")]
            return self.accept_files(sequence, clipboard, offer.files).await;
        }
        let Some(format) = [Format::Png, Format::Html, Format::Text]
            .into_iter()
            .find(|format| offer.formats.contains(&(*format as i32)))
        else {
            return Ok(());
        };
        send.send(super::crate_message(Payload::ClipboardRequest(
            wire::ClipboardRequest {
                sequence,
                format: format as i32,
            },
        )))
        .await?;
        let Some(Payload::ClipboardData(data)) = receive.recv().await?.payload else {
            return Err(Error::Protocol("missing clipboard data"));
        };
        if data.sequence != sequence || data.format() != format {
            return Err(Error::Protocol("clipboard response mismatch"));
        }
        let Some(Content::Data(bytes)) = data.content else {
            return Err(Error::Protocol("invalid clipboard content"));
        };
        if bytes.len() + data.alt_text.len() > MAX_SNAPSHOT {
            return Err(Error::Protocol("clipboard snapshot too large"));
        }
        let key = session_key(self.session.upgrade().ok_or(Error::Closed)?.as_ref());
        tokio::task::spawn_blocking(move || {
            self.check_incoming(sequence)?;
            let content = match format {
                Format::Text => ClipboardContent::Text(
                    String::from_utf8(bytes)
                        .map_err(|_| Error::Protocol("invalid clipboard text"))?,
                ),
                Format::Html => ClipboardContent::Html {
                    html: String::from_utf8(bytes)
                        .map_err(|_| Error::Protocol("invalid clipboard HTML"))?,
                    alt_text: data.alt_text,
                },
                Format::Png => ClipboardContent::Image(bytes),
                _ => return Err(Error::Protocol("unsupported clipboard item")),
            };
            clipboard.write_from_peer(content, key)?;
            Ok(())
        })
        .await
        .map_err(|_| Error::Closed)?
    }

    #[cfg(not(feature = "files"))]
    fn offer_files(&self, _: &ClipboardSnapshot, _: &mut wire::ClipboardOffer) -> Result<()> {
        Ok(())
    }
}

fn session_key(session: &SecureSession) -> [u8; 32] {
    session.info().handshake_hash
}

#[cfg(feature = "files")]
mod files;
#[cfg(feature = "files")]
use files::Files;
