use super::{Context, FeatureEvent};
use crate::{
    Error, Result, Role,
    core::ChannelKind,
    runtime::{MessageReceiver, MessageSender, message},
};
use kd_clipboard::{Clipboard, ClipboardContent as Content, ClipboardSnapshot};
#[cfg(feature = "files")]
use kd_clipboard::{FileContentProvider, FileDescriptor};
use kd_proto::v1::{
    self as wire, ClipboardFormat as Format, clipboard_data, session_message::Payload,
};
use prost::Message;
#[cfg(feature = "files")]
use std::{
    future::Future,
    io::{self, Read},
    sync::Weak,
};
use std::{
    sync::{Arc, atomic::Ordering},
    time::Duration,
};
#[cfg(feature = "files")]
use tokio::sync::mpsc;
use tokio::sync::oneshot;

/// Local clipboard switch and its revision within a feature context.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ClipboardState {
    /// Whether the channel is currently enabled locally.
    pub enabled: bool,
    /// Increases on every switch transition.
    pub revision: u64,
}

impl ClipboardState {
    fn update(&mut self, enabled: bool) -> bool {
        if self.enabled == enabled {
            return false;
        }
        self.enabled = enabled;
        self.revision += 1;
        true
    }
}

pub(super) fn app_managed(ctx: &Context) -> bool {
    cfg!(feature = "clipboard")
        && ctx.session.info().role == Role::Controller
        && ctx.options.app_clipboard
        && ctx.options.clipboard.is_none()
}

pub(super) fn collaboration_epoch(ctx: &Context) -> Option<u64> {
    ctx.collaboration
        .as_ref()
        .map_or(Some(0), |peer| peer.clipboard())
}

fn has_grant(ctx: &Context) -> bool {
    ctx.require(ctx.clip_in()).is_ok() || ctx.require(ctx.clip_out()).is_ok()
}

fn can_offer(ctx: &Context, epoch: u64) -> bool {
    ctx.clip_state.borrow().enabled
        && ctx.require(ctx.clip_out()).is_ok()
        && collaboration_epoch(ctx) == Some(epoch)
}

fn clear_offers(ctx: &Context) {
    ctx.offer.lock().expect("clipboard offer poisoned").take();
    ctx.app_offer
        .lock()
        .expect("app clipboard offer poisoned")
        .take();
}

fn update_enabled(ctx: &Context, enabled: bool) {
    ctx.clip_state.send_if_modified(|state| {
        let enabled = enabled && ctx.clip_active.load(Ordering::SeqCst) && has_grant(ctx);
        if !enabled {
            clear_offers(ctx);
        }
        state.update(enabled)
    });
}

pub(super) async fn backend(
    ctx: &Context,
    factory: Option<super::ClipboardFactory>,
) -> Result<Arc<dyn Clipboard>> {
    if let Some(factory) = factory.or_else(|| ctx.options.clipboard_factory.clone()) {
        return tokio::task::spawn_blocking(move || factory())
            .await
            .map_err(|_| Error::Closed)?
            .map_err(Error::Io);
    }
    Ok(ctx
        .clipboard
        .get_or_try_init(|| async {
            if let Some(clipboard) = &ctx.options.clipboard {
                return Ok(clipboard.clone());
            }
            if !ctx.options.native_clipboard {
                return Err(Error::PermissionDenied);
            }
            let clipboard = tokio::task::spawn_blocking(kd_clipboard::clipboard)
                .await
                .map_err(|_| Error::Closed)??;
            Ok::<Arc<dyn Clipboard>, Error>(Arc::from(clipboard))
        })
        .await?
        .clone())
}
pub(super) async fn enable(ctx: Arc<Context>, enabled: bool) -> Result<()> {
    if !cfg!(feature = "clipboard") {
        return Err(Error::Unsupported("clipboard"));
    }
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    let mut stream = ctx.clip_sender.lock().await;
    if !ctx.clip_active.load(Ordering::SeqCst) {
        *stream = None;
    }
    if !enabled && stream.is_none() {
        update_enabled(&ctx, false);
        return Ok(());
    }
    if enabled {
        if ctx.require(ctx.clip_in()).is_err() {
            ctx.require(ctx.clip_out())?;
        }
        ctx.negotiated(ChannelKind::Clipboard)?;
        if !app_managed(&ctx) {
            backend(&ctx, None).await?;
        }
    }
    if stream.is_none() {
        let (sender, receiver) = ctx.session.open_channel(ChannelKind::Clipboard).await?;
        let context = ctx.clone();
        let outgoing = sender.clone();
        let lifetime = Lifetime::acquire(ctx.clone())?;
        ctx.spawn(async move {
            let mut receiver = receiver;
            serve_inner(context, outgoing, &mut receiver, None, lifetime).await
        })?;
        *stream = Some(sender);
    }
    let sender = stream.as_ref().expect("clipboard stream opened");
    sender
        .send_wait(message(Payload::ClipboardControl(wire::ClipboardControl {
            enabled,
        })))
        .await?;
    update_enabled(&ctx, enabled);
    Ok(())
}

pub(super) struct AppOffer {
    sequence: u64,
    format: Format,
    transfer: Option<(wire::SessionMessage, oneshot::Sender<Result<()>>)>,
}

pub(super) async fn send(ctx: &Context, content: Content) -> Result<()> {
    if !app_managed(ctx) {
        return Err(Error::Unsupported("application clipboard"));
    }
    ctx.require(ctx.clip_out())?;
    let initial_state = *ctx.clip_state.borrow();
    if !initial_state.enabled {
        return Err(Error::PermissionDenied);
    }

    let preview = text_preview(Role::Controller, &content);
    let (format, bytes) = match content {
        Content::Text(text) => (Format::Text, text.into_bytes()),
        Content::Image(png) => (Format::Png, png),
        _ => return Err(Error::Unsupported("application clipboard format")),
    };
    if bytes.len() >= kd_proto::MAX_MESSAGE_SIZE {
        return Err(Error::Protocol("message exceeds size limit"));
    }
    let bytes = if format == Format::Png {
        validated_png(bytes).await?
    } else {
        bytes
    };

    let (completed, received) = oneshot::channel();
    let stream = ctx.clip_sender.lock().await;
    ctx.require(ctx.clip_out())?;
    let sender = stream.as_ref().ok_or(Error::Closed)?;
    let sequence = ctx.next_offer.fetch_add(1, Ordering::Relaxed);
    let data = message(Payload::ClipboardData(wire::ClipboardData {
        sequence,
        format: format as i32,
        content: Some(clipboard_data::Content::Data(bytes)),
        alt_text: String::new(),
    }));
    if data.encoded_len() > kd_proto::MAX_MESSAGE_SIZE {
        return Err(Error::Protocol("message exceeds size limit"));
    }
    {
        let state = ctx.clip_state.borrow();
        if *state != initial_state {
            return Err(Error::PermissionDenied);
        }
        let mut pending = ctx.app_offer.lock().expect("app clipboard offer poisoned");
        if pending.is_some() {
            return Err(Error::QueueFull);
        }
        *pending = Some(AppOffer {
            sequence,
            format,
            transfer: Some((data, completed)),
        });
    }
    let _pending = ClearAppOffer { ctx, sequence };
    sender
        .send(message(Payload::ClipboardOffer(wire::ClipboardOffer {
            sequence,
            formats: vec![format as i32],
            files: Vec::new(),
        })))
        .await?;
    drop(stream);
    tokio::time::timeout(Duration::from_secs(10), received)
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| {
            ctx.require(ctx.clip_out()).err().unwrap_or_else(|| {
                if ctx.clip_active.load(Ordering::SeqCst) && !ctx.clip_state.borrow().enabled {
                    Error::PermissionDenied
                } else {
                    Error::Closed
                }
            })
        })??;
    emit(ctx, format, false, preview, None, false);
    Ok(())
}

pub(super) fn sync_from_other_peer(ctx: &Context) -> Result<()> {
    if !cfg!(feature = "clipboard")
        || app_managed(ctx)
        || ctx.session.info().role != Role::Controller
    {
        return Err(Error::Unsupported("native clipboard sync"));
    }
    ctx.require(ctx.clip_out())?;
    if !ctx.clip_state.borrow().enabled {
        return Err(Error::PermissionDenied);
    }
    ctx.clip_refresh.notify_one();
    Ok(())
}

struct ClearAppOffer<'a> {
    ctx: &'a Context,
    sequence: u64,
}

impl Drop for ClearAppOffer<'_> {
    fn drop(&mut self) {
        let mut pending = self
            .ctx
            .app_offer
            .lock()
            .expect("app clipboard offer poisoned");
        if pending
            .as_ref()
            .is_some_and(|offer| offer.sequence == self.sequence && offer.transfer.is_some())
        {
            pending.take();
        }
    }
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    factory: Option<super::ClipboardFactory>,
) -> Result<()> {
    let lifetime = Lifetime::acquire(ctx.clone())?;
    serve_inner(ctx, sender, receiver, factory, lifetime).await
}

struct Lifetime(Arc<Context>);
impl Lifetime {
    fn acquire(ctx: Arc<Context>) -> Result<Self> {
        if ctx.clip_active.swap(true, Ordering::SeqCst) {
            return Err(Error::Protocol("duplicate clipboard stream"));
        }
        Ok(Self(ctx))
    }
}
impl Drop for Lifetime {
    fn drop(&mut self) {
        self.0.clip_state.send_if_modified(|state| {
            clear_offers(&self.0);
            self.0.clip_active.store(false, Ordering::SeqCst);
            state.update(false)
        });
    }
}

async fn serve_inner(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    factory: Option<super::ClipboardFactory>,
    _lifetime: Lifetime,
) -> Result<()> {
    if ctx.require(ctx.clip_in()).is_err() {
        ctx.require(ctx.clip_out())?;
    }
    let native = if factory.is_some() || !app_managed(&ctx) {
        let clipboard = backend(&ctx, factory).await?;
        let watching = clipboard.clone();
        let events = tokio::task::spawn_blocking(move || watching.watch())
            .await
            .map_err(|_| Error::Closed)??;
        Some((clipboard, events))
    } else {
        None
    };
    let mut grants = ctx.session.permission_changes();
    let mut tick = tokio::time::interval(Duration::from_millis(50));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut peer_sequence = 0;
    let mut requested = None;
    let mut written: Option<Vec<Content>> = None;
    let source = ctx.session.info().handshake_hash;
    loop {
        tokio::select! {
            change = grants.changed() => {
                change.map_err(|_| Error::Closed)?;
                if !has_grant(&ctx) {
                    update_enabled(&ctx, false);
                } else if ctx.require(ctx.clip_out()).is_err() && native.is_none() {
                    ctx.app_offer.lock().expect("app clipboard offer poisoned").take();
                }
            }
            refresh = async {
                tokio::select! {
                    _ = ctx.clip_refresh.notified() => true,
                    _ = tick.tick() => false,
                }
            }, if native.is_some() => {
                let (clipboard, events) = native.as_ref().expect("native clipboard");
                let mut changed = refresh;
                if !refresh {
                    while events.try_recv().is_ok() { changed = true; }
                }
                let Some(epoch) = collaboration_epoch(&ctx) else { continue; };
                if !changed || !can_offer(&ctx, epoch) { continue; }
                let reading = clipboard.clone();
                let snapshot = match tokio::task::spawn_blocking(move || {
                    if refresh { reading.read_from_other_peer(source) } else { reading.read_external_change() }
                }).await.map_err(|_| Error::Closed)? {
                    Ok(Some(snapshot)) => snapshot,
                    Ok(None) => continue,
                    Err(error) => {
                        tracing::debug!(%error, "clipboard read will retry on the next change");
                        continue;
                    }
                };
                let mut snapshot = snapshot;
                if refresh {
                    snapshot.contents.retain(|item| matches!(item, Content::Text(_) | Content::Image(_)));
                } else if written.as_ref().and_then(|contents| contents.first()) == snapshot.contents.first() {
                    continue;
                }
                if !can_offer(&ctx, epoch) { continue; }
                publish(&ctx, &sender, snapshot, epoch).await?;
            }
            incoming = receiver.recv() => match incoming?.payload {
                Some(Payload::ClipboardControl(control)) if ctx.session.info().role == Role::Device => {
                    update_enabled(&ctx, control.enabled);
                }
                Some(Payload::ClipboardOffer(offer)) => {
                    let Some(epoch) = collaboration_epoch(&ctx) else { continue; };
                    if !ctx.clip_state.borrow().enabled || ctx.require(ctx.clip_in()).is_err() { continue; }
                    if offer.sequence == 0 || offer.sequence <= peer_sequence || offer.formats.len() > 4 || offer.files.len() > 4096 { return Err(Error::Protocol("invalid clipboard offer")); }
                    peer_sequence = offer.sequence;
                    if native.is_none() && offer.formats.contains(&(Format::Files as i32))
                        && !offer.formats.contains(&(Format::Png as i32))
                    {
                        emit(&ctx, Format::Files, true, None, None, true);
                        continue;
                    }
                    let preferred = if native.is_some() {
                        &[Format::Png, Format::Files, Format::Html, Format::Text][..]
                    } else {
                        &[Format::Png, Format::Text, Format::Html][..]
                    };
                    let selected = preferred.iter().copied().find(|format| {
                        (*format != Format::Files || cfg!(feature = "files")) && offer.formats.contains(&(*format as i32))
                    });
                    let Some(format) = selected else { continue; };
                    match format {
                        #[cfg(feature="files")]
                        Format::Files => {
                        ctx.negotiated(ChannelKind::File)?;
                        let descriptors = descriptors(&offer.files)?;
                        let provider: Arc<dyn FileContentProvider> = Arc::new(RemoteFiles { context: Arc::downgrade(&ctx), sequence: offer.sequence, descriptors: descriptors.clone(), epoch });
                        let (clipboard, _) = native.as_ref().expect("file offers require a native clipboard");
                        let writing = clipboard.clone(); let copy = descriptors.clone();
                        let context = ctx.clone();
                        let applied = tokio::task::spawn_blocking(move || {
                            if collaboration_epoch(&context) != Some(epoch) { return Ok(false); }
                            writing.write_files_deferred(copy, provider).map(|_| true)
                        }).await.map_err(|_| Error::Closed)??;
                        if !applied { continue; }
                        written = Some(vec![Content::Files(descriptors)]);
                        emit(&ctx, format, true, None, None, false);
                        }
                        _ => {
                        requested = Some((offer.sequence, format, epoch));
                        sender.send_if(message(Payload::ClipboardRequest(wire::ClipboardRequest { sequence: offer.sequence, format: format as i32 })), || collaboration_epoch(&ctx) == Some(epoch)).await?;
                    }
                    }
                }
                Some(Payload::ClipboardRequest(request)) => {
                    let Some(epoch) = collaboration_epoch(&ctx) else { continue; };
                    if !ctx.clip_state.borrow().enabled || ctx.require(ctx.clip_out()).is_err() { continue; }
                    if native.is_none() {
                        let transfer = {
                            let mut pending = ctx.app_offer.lock().expect("app clipboard offer poisoned");
                            pending.as_mut()
                                .filter(|offer| offer.sequence == request.sequence && offer.format as i32 == request.format)
                                .and_then(|offer| offer.transfer.take())
                        };
                        if let Some((data, completed)) = transfer {
                            let result = sender.send_wait(data).await;
                            ctx.app_offer.lock().expect("app clipboard offer poisoned")
                                .take_if(|offer| offer.sequence == request.sequence);
                            let _ = completed.send(result);
                        }
                        continue;
                    }
                    let offer = ctx.offer.lock().expect("clipboard offer poisoned").clone();
                    let Some((sequence, snapshot, _)) = offer.filter(|(sequence, _, offered_epoch)| *sequence == request.sequence && *offered_epoch == epoch) else { continue; };
                    let mut alt_text = String::new();
                    let data = snapshot.contents.iter().find_map(|content| match (content, Format::try_from(request.format)) {
                        (Content::Text(text), Ok(Format::Text)) => Some(text.as_bytes().to_vec()),
                        (Content::Html { html, alt_text: alt }, Ok(Format::Html)) => { alt_text = alt.clone(); Some(html.as_bytes().to_vec()) },
                        (Content::Image(png), Ok(Format::Png)) => Some(png.clone()),
                        _ => None,
                    });
                    if let Some(data) = data { sender.send_if(message(Payload::ClipboardData(wire::ClipboardData { sequence, format: request.format, content: Some(clipboard_data::Content::Data(data)), alt_text })), || can_offer(&ctx, epoch)).await?; }
                }
                Some(Payload::ClipboardData(data)) => {
                    let Some(epoch) = collaboration_epoch(&ctx) else { continue; };
                    let state = *ctx.clip_state.borrow();
                    if !state.enabled || ctx.require(ctx.clip_in()).is_err() { continue; }
                    let format = Format::try_from(data.format).map_err(|_| Error::Protocol("invalid clipboard format"))?;
                    if requested.is_some_and(|(_, _, requested_epoch)| requested_epoch != epoch) {
                        continue;
                    }
                    if requested != Some((data.sequence, format, epoch)) {
                        // A response queued for an older offer can arrive after handoff.
                        if data.sequence < peer_sequence { continue; }
                        return Err(Error::Protocol("unsolicited clipboard data"));
                    }
                    requested = None;
                    let Some(clipboard_data::Content::Data(bytes)) = data.content else { return Err(Error::Protocol("invalid clipboard data")); };
                    let content = match format {
                        Format::Text => Content::Text(String::from_utf8(bytes).map_err(|_| Error::Protocol("invalid clipboard UTF-8"))?),
                        Format::Html => Content::Html { html: String::from_utf8(bytes).map_err(|_| Error::Protocol("invalid clipboard UTF-8"))?, alt_text: data.alt_text },
                        Format::Png => Content::Image(bytes),
                        _ => return Err(Error::Protocol("invalid clipboard representation")),
                    };
                    let preview = text_preview(ctx.session.info().role, &content);
                    if let Some((clipboard, _)) = &native {
                        let writing = clipboard.clone(); let copy = content.clone();
                        let context = ctx.clone();
                        let applied = tokio::task::spawn_blocking(move || {
                            if let Content::Image(ref png) = copy { kd_clipboard::formats::validate_png(png)?; }
                            if collaboration_epoch(&context) != Some(epoch)
                                || *context.clip_state.borrow() != state
                                || context.require(context.clip_in()).is_err() { return Ok(false); }
                            if context.session.info().role == Role::Controller {
                                writing.write_from_peer(copy, source)
                            } else {
                                match copy {
                                    Content::Text(text) => writing.write_text(&text),
                                    Content::Html { html, alt_text } => writing.write_html(&html, &alt_text),
                                    Content::Image(png) => writing.write_image(&png),
                                    _ => unreachable!("validated representation"),
                                }
                            }.map(|_| true)
                        }).await.map_err(|_| Error::Closed)??;
                        if !applied { continue; }
                        written = Some(vec![content]);
                        emit(&ctx, format, true, preview, None, false);
                    } else {
                        let content = app_content(content).await?;
                        if *ctx.clip_state.borrow() == state && ctx.require(ctx.clip_in()).is_ok() {
                            emit(&ctx, format, true, preview, Some(Arc::new(content)), false);
                        }
                    }
                }
                None => {},
                _ => return Err(Error::Protocol("unexpected clipboard message")),
            }
        }
    }
}

async fn validated_png(bytes: Vec<u8>) -> Result<Vec<u8>> {
    Ok(tokio::task::spawn_blocking(move || {
        kd_clipboard::formats::validate_png(&bytes)?;
        Ok::<_, kd_clipboard::Error>(bytes)
    })
    .await
    .map_err(|_| Error::Closed)??)
}

async fn app_content(content: Content) -> Result<Content> {
    match content {
        Content::Text(_) => Ok(content),
        Content::Html { alt_text, .. } => Ok(Content::Text(alt_text)),
        Content::Image(png) => Ok(Content::Image(validated_png(png).await?)),
        Content::Files(_) => unreachable!("file offers are skipped"),
    }
}

fn emit(
    ctx: &Context,
    format: Format,
    received: bool,
    preview: Option<String>,
    content: Option<Arc<Content>>,
    unsupported: bool,
) {
    let _ = ctx.events.send(FeatureEvent::Clipboard {
        format,
        received,
        preview,
        content,
        unsupported,
    });
}

fn text_preview(role: Role, content: &Content) -> Option<String> {
    if role != Role::Controller {
        return None;
    }
    let text = match content {
        Content::Text(text) => text,
        Content::Html { alt_text, .. } => alt_text,
        _ => return None,
    };
    let mut chars = text.chars().peekable();
    let mut preview = String::new();
    for _ in 0..40 {
        match chars.next() {
            Some('\r') => {
                chars.next_if_eq(&'\n');
                preview.push(' ');
            }
            Some('\n' | '\u{85}' | '\u{2028}' | '\u{2029}') => preview.push(' '),
            Some(ch) => preview.push(ch),
            None => break,
        }
    }
    (!preview.is_empty()).then_some(preview)
}

async fn publish(
    ctx: &Context,
    sender: &MessageSender,
    snapshot: ClipboardSnapshot,
    epoch: u64,
) -> Result<()> {
    let sequence = ctx.next_offer.fetch_add(1, Ordering::Relaxed);
    let mut formats = Vec::new();
    let mut first_offer = None;
    #[cfg(feature = "files")]
    let mut files = Vec::new();
    #[cfg(not(feature = "files"))]
    let files = Vec::new();
    for content in &snapshot.contents {
        let format = match content {
            Content::Text(_) => Format::Text,
            Content::Html { .. } => Format::Html,
            Content::Image(_) => Format::Png,
            #[cfg(feature = "files")]
            Content::Files(descriptors) => {
                if snapshot.file_provider.is_none() {
                    continue;
                }
                kd_clipboard::validate_files(descriptors)?;
                files = descriptors
                    .iter()
                    .map(|entry| wire::FileEntry {
                        name: entry.path.rsplit('/').next().unwrap_or_default().into(),
                        size: entry.size,
                        modified_unix_ms: entry.modified_unix_ms.and_then(|n| n.try_into().ok()),
                        relative_path: entry.path.clone(),
                        kind: if entry.is_directory {
                            wire::FileKind::Directory as i32
                        } else {
                            wire::FileKind::Regular as i32
                        },
                    })
                    .collect();
                Format::Files
            }
            #[cfg(not(feature = "files"))]
            Content::Files(_) => continue,
        };
        first_offer.get_or_insert_with(|| (format, text_preview(ctx.session.info().role, content)));
        if !formats.contains(&(format as i32)) {
            formats.push(format as i32);
        }
    }
    let Some((format, preview)) = first_offer else {
        return Ok(());
    };
    *ctx.offer.lock().expect("clipboard offer poisoned") =
        Some((sequence, Arc::new(snapshot), epoch));
    let sent = sender
        .send_if(
            message(Payload::ClipboardOffer(wire::ClipboardOffer {
                sequence,
                formats,
                files,
            })),
            || can_offer(ctx, epoch),
        )
        .await?;
    if sent {
        emit(ctx, format, false, preview, None, false);
    }
    Ok(())
}
#[cfg(feature = "files")]
/// Validates an incoming clipboard file list and converts it to native descriptors.
pub fn descriptors(entries: &[wire::FileEntry]) -> Result<Vec<FileDescriptor>> {
    let descriptors: Vec<_> = entries
        .iter()
        .map(|entry| {
            if !matches!(
                wire::FileKind::try_from(entry.kind),
                Ok(wire::FileKind::Regular | wire::FileKind::Directory)
            ) {
                return Err(Error::Protocol("invalid clipboard file kind"));
            }
            Ok(FileDescriptor {
                path: entry.relative_path.clone(),
                size: entry.size,
                modified_unix_ms: entry.modified_unix_ms.and_then(|n| n.try_into().ok()),
                is_directory: entry.kind == wire::FileKind::Directory as i32,
            })
        })
        .collect::<Result<_>>()?;
    kd_clipboard::validate_files(&descriptors)?;
    Ok(descriptors)
}

#[cfg(feature = "files")]
struct RemoteFiles {
    epoch: u64,
    context: Weak<Context>,
    sequence: u64,
    descriptors: Vec<FileDescriptor>,
}
#[cfg(feature = "files")]
/// Synchronous reader for a bounded asynchronous clipboard transfer.
pub struct NetworkReader {
    pub(super) chunks: mpsc::Receiver<io::Result<Vec<u8>>>,
    pub(super) current: io::Cursor<Vec<u8>>,
    pub(super) completed: bool,
}
#[cfg(feature = "files")]
impl NetworkReader {
    /// Wraps validated chunks. An empty vector marks successful completion.
    pub fn new(chunks: mpsc::Receiver<io::Result<Vec<u8>>>) -> Self {
        Self {
            chunks,
            current: io::Cursor::new(Vec::new()),
            completed: false,
        }
    }
}
#[cfg(feature = "files")]
impl Read for NetworkReader {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        if bytes.is_empty() || self.completed {
            return Ok(0);
        }
        loop {
            let n = self.current.read(bytes)?;
            if n != 0 {
                return Ok(n);
            }
            match self.chunks.blocking_recv() {
                Some(Ok(data)) if data.is_empty() => {
                    self.completed = true;
                    return Ok(0);
                }
                Some(Ok(data)) => self.current = io::Cursor::new(data),
                Some(Err(error)) => return Err(error),
                None => {
                    return Err(io::Error::new(
                        io::ErrorKind::UnexpectedEof,
                        "clipboard transfer interrupted",
                    ));
                }
            }
        }
    }
}
#[cfg(feature = "files")]
impl FileContentProvider for RemoteFiles {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let descriptor = self
            .descriptors
            .get(index)
            .filter(|d| !d.is_directory)
            .ok_or_else(|| {
                io::Error::new(io::ErrorKind::InvalidInput, "invalid clipboard file index")
            })?
            .clone();
        let ctx = self
            .context
            .upgrade()
            .ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "clipboard session ended"))?;
        if collaboration_epoch(&ctx) != Some(self.epoch) {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "clipboard control changed",
            ));
        }
        let sequence = self.sequence;
        let (tx, chunks) = mpsc::channel(2);
        let sending = tx.clone();
        let context = ctx.clone();
        ctx.spawn(async move {
            let result = pull_file(context, sequence, index, descriptor.size, sending).await;
            let completion = result
                .map(|_| Vec::new())
                .map_err(|error| io::Error::other(error.to_string()));
            let _ = tx.send(completion).await;
            Ok(())
        })
        .map_err(io::Error::other)?;
        Ok(Box::new(NetworkReader::new(chunks)))
    }
}
#[cfg(feature = "files")]
async fn disabled(ctx: &Context) {
    let mut enabled = ctx.clip_state.subscribe();
    loop {
        if !enabled.borrow_and_update().enabled {
            return;
        }
        if enabled.changed().await.is_err() {
            return;
        }
    }
}
#[cfg(feature = "files")]
async fn receive(receiver: &mut MessageReceiver) -> Result<wire::SessionMessage> {
    tokio::time::timeout(Duration::from_secs(30), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)?
}
#[cfg(feature = "files")]
async fn pull_file(
    ctx: Arc<Context>,
    sequence: u64,
    index: usize,
    size: u64,
    chunks: mpsc::Sender<io::Result<Vec<u8>>>,
) -> Result<()> {
    ctx.require(ctx.clip_in())?;
    ctx.negotiated(ChannelKind::File)?;
    if !ctx.clip_state.borrow().enabled {
        return Err(Error::PermissionDenied);
    }
    let read = wire::OpenRead {
        clipboard_sequence: sequence,
        clipboard_file_index: index as u32,
        ..Default::default()
    };
    pull_data(
        &ctx.session,
        read,
        size,
        chunks,
        || ctx.require(ctx.clip_in()),
        async {
            tokio::select! {
                _ = ctx.denied(ctx.clip_in()) => {},
                _ = disabled(&ctx) => {},
            }
        },
    )
    .await
}

#[cfg(feature = "files")]
/// Pulls only the requested file stream, enforcing its size and checksum.
pub async fn pull_data(
    session: &super::SecureSession,
    mut read: wire::OpenRead,
    size: u64,
    chunks: mpsc::Sender<io::Result<Vec<u8>>>,
    allowed: impl Fn() -> Result<()>,
    stop: impl Future<Output = ()>,
) -> Result<()> {
    allowed()?;
    // Complete the opening exchange before allowing feature cancellation. The
    // initial response proves the peer consumed the preamble, so subsequent
    // feature cancellation can safely reset the stream.
    let (sender, mut receiver) = session.open_channel(ChannelKind::File).await?;
    let request_id = if session.info().role == Role::Controller {
        2
    } else {
        1
    };
    read.request_id = request_id;
    sender.send(message(Payload::OpenRead(read))).await?;
    match receive(&mut receiver).await?.payload {
        Some(Payload::FileAck(ack))
            if ack.request_id == request_id
                && ack.offset == 0
                && ack.total_size == size
                && ack.prefix_checksum == blake3::hash(&[]).as_bytes() => {}
        _ => return Err(Error::Protocol("clipboard file open refused")),
    }
    let transfer = async {
        let mut offset = 0;
        let mut hasher = blake3::Hasher::new();
        loop {
            allowed()?;
            match receive(&mut receiver).await?.payload {
                Some(Payload::FileChunk(chunk))
                    if chunk.request_id == request_id
                        && chunk.offset == offset
                        && !chunk.data.is_empty()
                        && chunk.data.len() <= kd_fs::CHUNK_SIZE
                        && chunk.data.len() as u64 <= size.saturating_sub(offset) =>
                {
                    allowed()?;
                    offset += chunk.data.len() as u64;
                    hasher.update(&chunk.data);
                    chunks
                        .send(Ok(chunk.data))
                        .await
                        .map_err(|_| Error::Closed)?;
                }
                Some(Payload::FileDone(done))
                    if done.request_id == request_id
                        && offset == size
                        && done.algorithm == wire::ChecksumAlgorithm::Blake3 as i32
                        && done.checksum == hasher.finalize().as_bytes() =>
                {
                    allowed()?;
                    sender.send_wait(message(Payload::FileDone(done))).await?;
                    sender.finish().await?;
                    return Ok(());
                }
                _ => return Err(Error::Protocol("invalid deferred file data")),
            }
        }
    };
    tokio::select! {
        biased;
        _ = stop => Err(Error::PermissionDenied),
        result = transfer => result,
    }
}
#[cfg(feature = "files")]
pub(super) async fn serve_file(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    read: wire::OpenRead,
) -> Result<()> {
    let result = tokio::select! {
        result = send_file(ctx.clone(), sender.clone(), receiver, read.clone()) => result,
        _ = ctx.denied(ctx.clip_out()) => Err(Error::PermissionDenied),
        _ = disabled(&ctx) => Err(Error::PermissionDenied),
    };
    if result.is_err() {
        let _ = sender
            .send_wait(message(Payload::FileError(wire::FileError {
                request_id: read.request_id,
                code: wire::FileErrorCode::PermissionDenied as i32,
            })))
            .await;
    }
    let _ = sender.finish().await;
    result
}
#[cfg(feature = "files")]
async fn send_file(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    read: wire::OpenRead,
) -> Result<()> {
    ctx.require(ctx.clip_out())?;
    if !read.path.is_empty()
        || read.offset != 0
        || read.request_id == 0
        || !read.prefix_checksum.is_empty()
        || read.app_view_file_id != 0
    {
        return Err(Error::Protocol("invalid clipboard file request"));
    }
    let snapshot = ctx
        .offer
        .lock()
        .expect("clipboard offer poisoned")
        .as_ref()
        .filter(|(sequence, _, epoch)| {
            *sequence == read.clipboard_sequence && collaboration_epoch(&ctx) == Some(*epoch)
        })
        .map(|(_, snapshot, _)| snapshot.clone())
        .ok_or(Error::PermissionDenied)?;
    let descriptors = snapshot
        .contents
        .iter()
        .find_map(|c| {
            if let Content::Files(d) = c {
                Some(d)
            } else {
                None
            }
        })
        .ok_or(Error::PermissionDenied)?;
    let descriptor = descriptors
        .get(read.clipboard_file_index as usize)
        .filter(|d| !d.is_directory)
        .ok_or(Error::PermissionDenied)?
        .clone();
    let provider = snapshot
        .file_provider
        .clone()
        .ok_or(Error::PermissionDenied)?;
    send_data(sender, receiver, read, descriptor.size, provider, || {
        ctx.require(ctx.clip_out())
    })
    .await
}

#[cfg(feature = "files")]
/// Streams a selected clipboard file with exact length and checksum validation.
pub async fn send_data(
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    read: wire::OpenRead,
    size: u64,
    provider: Arc<dyn FileContentProvider>,
    allowed: impl Fn() -> Result<()>,
) -> Result<()> {
    allowed()?;
    let mut source =
        tokio::task::spawn_blocking(move || provider.open(read.clipboard_file_index as usize))
            .await
            .map_err(|_| Error::Closed)??;
    sender
        .send(message(Payload::FileAck(wire::FileAck {
            request_id: read.request_id,
            total_size: size,
            prefix_checksum: blake3::hash(&[]).as_bytes().to_vec(),
            ..Default::default()
        })))
        .await?;
    let mut offset = 0;
    let mut hasher = blake3::Hasher::new();
    loop {
        let (reader, data) = tokio::task::spawn_blocking(move || {
            let mut data = vec![0; kd_fs::CHUNK_SIZE];
            let n = source.read(&mut data)?;
            data.truncate(n);
            Ok::<_, io::Error>((source, data))
        })
        .await
        .map_err(|_| Error::Closed)??;
        source = reader;
        allowed()?;
        if data.is_empty() {
            break;
        }
        if data.len() as u64 > size.saturating_sub(offset) {
            return Err(Error::Protocol("deferred file size changed"));
        }
        hasher.update(&data);
        let length = data.len();
        sender
            .send(message(Payload::FileChunk(wire::FileChunk {
                request_id: read.request_id,
                offset,
                data,
            })))
            .await?;
        offset += length as u64;
    }
    if offset != size {
        return Err(Error::Protocol("deferred file size changed"));
    }
    let done = wire::FileDone {
        request_id: read.request_id,
        algorithm: wire::ChecksumAlgorithm::Blake3 as i32,
        checksum: hasher.finalize().as_bytes().to_vec(),
    };
    sender
        .send_wait(message(Payload::FileDone(done.clone())))
        .await?;
    if receive(receiver).await?.payload != Some(Payload::FileDone(done)) {
        return Err(Error::Protocol("clipboard file acknowledgement missing"));
    }
    // Let the requester finish its write half before dropping this receiver;
    // an early RESET can otherwise race its final acknowledgement/FIN.
    let _ = tokio::time::timeout(Duration::from_secs(2), async {
        while receiver.recv().await.is_ok() {}
    })
    .await;
    Ok(())
}
