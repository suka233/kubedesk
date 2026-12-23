use std::{
    future::Future,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};

use futures::FutureExt;
use kd_capture::popup_trace::uptime_us;
use kd_crypto::{
    DatagramOpener, DatagramSealer, DeviceIdentity, EstablishedSession, KnownPeers, PublicIdentity,
    SessionHandshake, TofuResult,
};
use kd_proto::{
    NegotiatedCapabilities,
    v1::{
        Close, CloseReason, ControlSwitch, Feature, Permission, Ping, Pong, SecondScreenMessage,
        SessionMessage, VideoClockReply, session_message::Payload,
    },
};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics, QuicPathStats};
use prost::Message;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{Notify, broadcast, mpsc, oneshot, watch},
    task::JoinHandle,
};

use super::diagnostics::{Measurement, SessionDiagnostics, Timings};
use super::message;
use super::migration::{
    BoundStream, MigratingLink, MigrationStatus, PathPreference, RecoveryHandle,
};
use super::video_timing::{SessionVideoTiming, clock_us};
use crate::{
    Error, Result, Role,
    core::{self, ChannelKind, Channels, MessageDecoder, MessageEncoder, PeerLabel},
};

const QUEUE_SIZE: usize = 4;
const CLOSE_TIMEOUT: Duration = Duration::from_secs(2);

pub(crate) struct CancellationGuard(Option<Arc<dyn Link>>);
impl CancellationGuard {
    pub(super) fn new(link: Arc<dyn Link>) -> Self {
        Self(Some(link))
    }
    pub(crate) fn disarm(&mut self) {
        self.0 = None;
    }
}
impl Drop for CancellationGuard {
    fn drop(&mut self) {
        if let Some(link) = &self.0 {
            link.close("session operation cancelled");
        }
    }
}

/// Local metadata and the persistent device identity used for this connection.
pub struct SessionIdentity<'a> {
    pub key: &'a DeviceIdentity,
    pub id: &'a str,
    pub name: &'a str,
}

/// Expected remote registration; an optional key pins the current handshake.
/// An empty ID accepts the authenticated peer's label, for offline direct connections.
pub struct ExpectedPeer<'a> {
    pub id: &'a str,
    pub public_key: Option<PublicIdentity>,
}

/// Handshake outcome. A changed cached key remains unapproved until explicitly confirmed.
#[derive(Clone, Debug)]
pub struct SessionInfo {
    pub role: Role,
    pub local_identity: PublicIdentity,
    pub peer_identity: PublicIdentity,
    pub peer: PeerLabel,
    pub sas: String,
    pub tofu: TofuResult,
    pub handshake_hash: [u8; 32],
}

/// Verified permissions and the role-specific capability intersection.
#[derive(Clone, Debug)]
pub struct SessionReady {
    pub permissions: Vec<Permission>,
    /// Platform reported by the peer during the encrypted Hello exchange.
    pub peer_platform: kd_proto::v1::Platform,
    /// Account display name from Hello, or the existing device label.
    pub peer_display_name: String,
    /// Presentation platform, including the command-line client.
    pub peer_participant_platform: kd_proto::v1::Platform,
    /// Peer host mode from the authenticated Hello exchange.
    pub peer_elevation_mode: kd_proto::v1::ElevationMode,
    /// Both peers support input status and extended close reasons.
    pub session_health: bool,
    /// Both peers support the window match takeover operation and notification.
    pub(super) match_window_takeover: bool,
    /// Controller's original request, bounding subsequent explicit local grants.
    pub requested_permissions: Vec<Permission>,
    /// The host requires a cooperating controller to keep local recording active.
    pub recording_required: bool,
    pub negotiated: NegotiatedCapabilities,
    pub(super) video_codecs: Vec<kd_proto::v1::Codec>,
    /// Selected source and approved receiving screen for a cast.
    pub cast: Option<super::CastSession>,
    /// A dedicated display-initiated second screen.
    pub second_screen: Option<kd_proto::v1::SecondScreenSetup>,
    /// The ordinary host can accept a companion cast authorized by this session.
    pub peer_second_screen_companion: bool,
    pub(super) second_screen_control: bool,
    /// The login the controller named in advance, as seen by the host.
    pub(super) windows_session_hint: Option<super::WindowsSessionSelector>,
}

impl SessionReady {
    /// Whether this session carries a dedicated second screen.
    pub fn is_second_screen(&self) -> bool {
        self.second_screen.is_some()
            || self
                .cast
                .as_ref()
                .is_some_and(|cast| cast.request.second_screen.is_some())
    }

    /// Whether the controller asked for port forwarding alone. Such a session shares no
    /// desktop, so it depends on nobody being signed in and outlives any login.
    pub fn tunnel_only(&self) -> bool {
        self.requested_permissions == [Permission::Tunnel]
    }

    pub(super) fn supports_video_codec_switch(&self) -> bool {
        !self.video_codecs.is_empty()
            && self
                .negotiated
                .features
                .contains(&kd_proto::v1::Feature::VideoCodecSwitch)
    }

    pub(super) fn video_fallback_codecs(&self) -> impl Iterator<Item = kd_proto::v1::Codec> + '_ {
        use kd_proto::v1::Codec;

        let can_switch = self.supports_video_codec_switch();
        // Older peers only accept the initial codec and the VP9/VP8 fallbacks.
        self.video_codecs
            .iter()
            .copied()
            .enumerate()
            .filter_map(move |(index, codec)| {
                (can_switch || index == 0 || matches!(codec, Codec::Vp9 | Codec::Vp8))
                    .then_some(codec)
            })
    }
}

/// Observable session termination; only an authenticated Close carries a normal reason.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SessionEnd {
    Open,
    Closed(CloseReason),
    /// Another controller of the same desktop ended the session. Carries its display name.
    DisconnectedBy(String),
    Disconnected(String),
}

impl From<&Close> for SessionEnd {
    fn from(close: &Close) -> Self {
        match (close.reason(), &close.disconnected_by) {
            (CloseReason::DisconnectedByHost, Some(name)) => {
                Self::DisconnectedBy(super::collaboration_display_name(name))
            }
            (reason, _) => Self::Closed(reason),
        }
    }
}

impl SessionEnd {
    /// Stable machine-readable close reason. Transport diagnostics stay local.
    pub fn code(&self) -> &'static str {
        match self {
            Self::Open | Self::Closed(CloseReason::Unspecified) => "unknown",
            Self::Closed(CloseReason::Normal) => "normal",
            Self::Closed(CloseReason::ProtocolError) => "protocol_error",
            Self::Closed(CloseReason::AuthFailed) => "auth_failed",
            Self::Closed(CloseReason::PermissionDenied) => "permission_denied",
            Self::Closed(CloseReason::IdleTimeout) => "idle_timeout",
            Self::Closed(CloseReason::InternalError) => "internal_error",
            Self::Closed(CloseReason::DisconnectedByHost) => "disconnected_by_host",
            Self::Closed(CloseReason::HostShutdown) => "host_shutdown",
            Self::Closed(CloseReason::EndedByPolicy) => "ended_by_policy",
            Self::Closed(CloseReason::WindowsSessionEnded) => "windows_session_ended",
            Self::Closed(CloseReason::CastReplaced) => "replaced",
            Self::DisconnectedBy(_) => "disconnected_by_participant",
            Self::Closed(CloseReason::ConnectionLost) => "connection_lost",
            Self::Disconnected(_) => "network",
        }
    }
}

#[cfg(test)]
mod end_tests {
    use super::*;

    #[test]
    fn session_end_codes_cover_the_wire_reasons_and_hide_transport_details() {
        for (reason, code) in [
            (CloseReason::Unspecified, "unknown"),
            (CloseReason::Normal, "normal"),
            (CloseReason::ProtocolError, "protocol_error"),
            (CloseReason::AuthFailed, "auth_failed"),
            (CloseReason::PermissionDenied, "permission_denied"),
            (CloseReason::IdleTimeout, "idle_timeout"),
            (CloseReason::InternalError, "internal_error"),
            (CloseReason::DisconnectedByHost, "disconnected_by_host"),
            (CloseReason::HostShutdown, "host_shutdown"),
            (CloseReason::EndedByPolicy, "ended_by_policy"),
            (CloseReason::WindowsSessionEnded, "windows_session_ended"),
            (CloseReason::CastReplaced, "replaced"),
            (CloseReason::ConnectionLost, "connection_lost"),
        ] {
            assert_eq!(SessionEnd::Closed(reason).code(), code);
        }
        assert_eq!(
            SessionEnd::DisconnectedBy("Alex".into()).code(),
            "disconnected_by_participant"
        );
        assert_eq!(
            SessionEnd::Disconnected("transport diagnostic".into()).code(),
            "network"
        );
        assert_eq!(SessionEnd::Open.code(), "unknown");
    }
}

/// Events for application UI and diagnostics. Lagging subscribers may miss old events.
#[derive(Clone, Debug)]
pub enum SessionEvent {
    Negotiated(NegotiatedCapabilities),
    Permissions(Vec<Permission>),
    Displays(kd_proto::v1::DisplayList),
    /// Windows interactive desktop inventory or attachment changed.
    WindowsSessions(super::WindowsSessions),
    CursorShape(kd_proto::v1::CursorShape),
    CursorPosition(kd_proto::v1::CursorPosition),
    CursorHidden,
    /// The controller displayed its first frame using a replacement codec.
    VideoCodecChanged(kd_proto::v1::Codec),
    /// A display presented its first frame using a replacement codec.
    DisplayCodecChanged {
        display_id: u64,
        codec: kd_proto::v1::Codec,
    },
    /// An individual display could not capture, encode, or decode video.
    DisplayStreamFailed(kd_proto::v1::DisplayStreamFailure),
    /// A display delivered its first frame after reporting a stream failure.
    DisplayStreamRecovered {
        display_id: u64,
    },
    /// A remote application input or system-window notification from the host.
    AppViewNotice(super::AppViewNotice),
    /// Cumulative position of a window being dragged through remote input.
    /// Legacy event retained for API compatibility. It is no longer emitted.
    AppViewDrag(kd_proto::v1::AppViewDrag),
    /// A visible notification from the remote application owned by this session.
    AppViewNotification(kd_proto::v1::AppViewNotification),
    /// The current Dock badge of the remote application, empty when cleared.
    AppViewBadge(kd_proto::v1::AppViewBadge),
    /// Insertion rectangle of the remote application, or a clear update.
    AppViewCaret(kd_proto::v1::AppViewCaret),
    /// File selection changes for the active application drag.
    AppViewFiles(kd_proto::v1::AppViewFiles),
    InputRejected,
    HostInputStatus(kd_proto::v1::HostInputIssue),
    /// Lock state of the host's macOS login, if reported.
    MacosScreenLocked(Option<bool>),
    LinkStatus(super::LinkStatus),
    Activity(super::ActivityKind),
    Congestion(super::host::CongestionSample),
    /// A playable recording segment has been opened at this local path.
    #[cfg(feature = "recording")]
    RecordingSegment(std::path::PathBuf),
    Ended(SessionEnd),
}

/// Read-only byte accounting retained after a session driver has been dropped.
#[derive(Clone)]
pub struct SessionTraffic(Arc<TrafficCounters>);

#[derive(Default)]
struct TrafficCounters {
    sent: AtomicU64,
    received: AtomicU64,
}

impl SessionTraffic {
    /// Cumulative encrypted application bytes sent by this endpoint.
    pub fn bytes_sent(&self) -> u64 {
        self.0.sent.load(Ordering::Relaxed)
    }

    /// Cumulative encrypted application bytes received by this endpoint.
    pub fn bytes_received(&self) -> u64 {
        self.0.received.load(Ordering::Relaxed)
    }

    /// Cumulative encrypted application bytes in both directions.
    pub fn total_bytes(&self) -> u64 {
        self.bytes_sent().saturating_add(self.bytes_received())
    }
}

struct Lifetime {
    link: Arc<dyn Link>,
    migration: Option<Arc<MigratingLink>>,
    end: watch::Sender<SessionEnd>,
    peer_close: watch::Sender<Option<Close>>,
    /// The controller that had this session disconnected. A missing acknowledgement
    /// must not turn that into a lost connection.
    disconnected_by: OnceLock<String>,
    local_close: watch::Sender<Option<CloseReason>>,
    close_sent: AtomicBool,
    events: broadcast::Sender<SessionEvent>,
    traffic: SessionTraffic,
    timings: Timings,
    video_timing: OnceLock<SessionVideoTiming>,
    received: Mutex<tokio::time::Instant>,
    grants: watch::Sender<Vec<Permission>>,
    #[cfg(feature = "audio")]
    voice_epoch: AtomicU64,
    activity: Mutex<super::health::ActivityThrottle>,
    active_at: Mutex<tokio::time::Instant>,
    role: Role,
    media_host: AtomicBool,
}

impl Lifetime {
    fn received(&self) {
        *self.received.lock().expect("receive clock poisoned") = tokio::time::Instant::now();
    }
    fn activity(&self, message: &SessionMessage, outgoing: bool) {
        if !self.media_host.load(Ordering::Relaxed) {
            return;
        }
        if super::health::idle_activity(message, &self.grants.borrow(), outgoing) {
            self.mark_active();
        }
        let kind = if outgoing {
            super::health::authorized_outgoing_activity(message, &self.grants.borrow())
        } else {
            super::health::authorized_activity(message, &self.grants.borrow())
        };
        if let Some(kind) = kind
            && self
                .activity
                .lock()
                .expect("activity throttle poisoned")
                .allow(kind, tokio::time::Instant::now())
        {
            let _ = self.events.send(SessionEvent::Activity(kind));
        }
    }
    fn mark_active(&self) {
        if self.media_host.load(Ordering::Relaxed) {
            *self.active_at.lock().expect("activity clock poisoned") = tokio::time::Instant::now();
        }
    }
    fn end(&self, end: SessionEnd) {
        let end = match self.disconnected_by.get() {
            Some(name) => SessionEnd::DisconnectedBy(name.clone()),
            None => end,
        };
        if matches!(end, SessionEnd::Closed(_) | SessionEnd::DisconnectedBy(_))
            && let Some(migration) = &self.migration
        {
            migration.disable_recovery();
        }
        self.end.send_if_modified(|state| {
            if *state != SessionEnd::Open {
                return false;
            }
            *state = end.clone();
            let _ = self.events.send(SessionEvent::Ended(end));
            true
        });
    }
    fn fail(&self, error: impl std::fmt::Display) {
        // An authenticated Close may be followed immediately by transport close,
        // while its echo write is still waking the control receiver. Preserve
        // that proven reason when another I/O task observes the disconnect first.
        if let Some(close) = &*self.peer_close.borrow() {
            self.end(close.into());
            return;
        }
        self.end(SessionEnd::Disconnected(error.to_string()));
        self.link.close("session disconnected");
    }
}

struct Tasks {
    runtime: tokio::runtime::Handle,
    handles: Mutex<Vec<JoinHandle<()>>>,
    active: Arc<AtomicUsize>,
    stopped: AtomicBool,
}

struct Active(Arc<AtomicUsize>);
impl Drop for Active {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

impl Tasks {
    fn new() -> Self {
        Self {
            runtime: tokio::runtime::Handle::current(),
            handles: Mutex::default(),
            active: Arc::default(),
            stopped: AtomicBool::new(false),
        }
    }

    fn spawn(&self, future: impl Future<Output = ()> + Send + 'static) {
        let mut handles = self.handles.lock().expect("task registry poisoned");
        if self.stopped.load(Ordering::SeqCst) {
            return;
        }
        self.active.fetch_add(1, Ordering::SeqCst);
        let active = Active(self.active.clone());
        // Stream halves can be dropped while the caller's executor is unwinding
        // or from a thread that has never entered a runtime.
        let handle = self.runtime.spawn(async move {
            let _active = active;
            future.await;
        });
        handles.retain(|handle| !handle.is_finished());
        handles.push(handle);
    }
    async fn stop(&self) {
        let handles = {
            let mut handles = self.handles.lock().expect("task registry poisoned");
            self.stopped.store(true, Ordering::SeqCst);
            std::mem::take(&mut *handles)
        };
        for handle in &handles {
            handle.abort();
        }
        for handle in handles {
            let _ = handle.await;
        }
    }
}
impl Drop for Tasks {
    fn drop(&mut self) {
        for handle in self
            .handles
            .get_mut()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .drain(..)
        {
            handle.abort();
        }
    }
}

struct Outgoing {
    message: Option<SessionMessage>,
    raw: Option<Vec<u8>>,
    acknowledged: Option<oneshot::Sender<()>>,
    popup: Option<Box<(Instant, PopupVideoTiming)>>,
}

#[derive(Clone, Copy)]
pub(super) struct PopupVideoTiming {
    pub(super) sample: Instant,
    pub(super) encode_queued: Instant,
    pub(super) encode_started: Instant,
    pub(super) encoded: Instant,
}

#[derive(Default)]
struct WriteState {
    active: AtomicBool,
    finished: Notify,
}

/// Bounded, ordered message sending. Enqueue is cancellation safe; writes belong to a driver task.
#[derive(Clone)]
pub struct MessageSender {
    sender: mpsc::Sender<Outgoing>,
    kind: ChannelKind,
    writing: Arc<WriteState>,
    tunnel_ready: Arc<AtomicBool>,
}

impl MessageSender {
    fn validate(&self, message: &SessionMessage) -> Result<()> {
        core::validate_channel(self.kind, message)?;
        if message.encoded_len() > kd_proto::MAX_MESSAGE_SIZE {
            return Err(Error::Protocol("message exceeds size limit"));
        }
        if matches!(&message.payload, Some(Payload::TunnelResult(result)) if result.status == kd_proto::v1::TunnelStatus::Success as i32)
        {
            self.tunnel_ready.store(true, Ordering::Release);
        }
        Ok(())
    }
    pub(super) fn tunnel_ready(&self) -> bool {
        self.tunnel_ready.load(Ordering::Acquire)
    }
    /// Waits for queue capacity; successful return means enqueued, not delivered.
    pub async fn send(&self, message: SessionMessage) -> Result<()> {
        self.validate(&message)?;
        self.sender
            .send(Outgoing {
                message: Some(message),
                raw: None,
                acknowledged: None,
                popup: None,
            })
            .await
            .map_err(|_| Error::Closed)
    }
    pub(super) async fn send_if(
        &self,
        message: SessionMessage,
        allowed: impl FnOnce() -> bool,
    ) -> Result<bool> {
        self.validate(&message)?;
        let slot = self.sender.reserve().await.map_err(|_| Error::Closed)?;
        if !allowed() {
            return Ok(false);
        }
        slot.send(Outgoing {
            message: Some(message),
            raw: None,
            acknowledged: None,
            popup: None,
        });
        Ok(true)
    }
    /// Waits until the full message has been written and flushed to the transport.
    pub async fn send_wait(&self, message: SessionMessage) -> Result<()> {
        self.validate(&message)?;
        let (acknowledged, received) = oneshot::channel();
        self.sender
            .send(Outgoing {
                message: Some(message),
                raw: None,
                acknowledged: Some(acknowledged),
                popup: None,
            })
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)
    }
    /// Enqueues without waiting; use queue pressure to discard disposable video frames.
    pub fn try_send(&self, message: SessionMessage) -> Result<()> {
        self.try_send_with_popup_trace(message, None)
    }

    pub(super) fn try_send_with_popup_trace(
        &self,
        message: SessionMessage,
        popup: Option<PopupVideoTiming>,
    ) -> Result<()> {
        self.validate(&message)?;
        self.sender
            .try_send(Outgoing {
                message: Some(message),
                raw: None,
                acknowledged: None,
                popup: popup.map(|timing| Box::new((Instant::now(), timing))),
            })
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => Error::QueueFull,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })
    }
    /// Sends raw encrypted tunnel bytes after its successful handshake.
    pub async fn send_raw(&self, bytes: Vec<u8>) -> Result<()> {
        if self.kind != ChannelKind::Tunnel || bytes.len() > 65536 {
            return Err(Error::Protocol("invalid raw tunnel write"));
        }
        self.sender
            .send(Outgoing {
                message: None,
                raw: Some(bytes),
                acknowledged: None,
                popup: None,
            })
            .await
            .map_err(|_| Error::Closed)
    }
    /// Half-closes a feature stream after queued messages have drained.
    pub async fn finish(&self) -> Result<()> {
        let (ack, done) = oneshot::channel();
        self.sender
            .send(Outgoing {
                message: None,
                raw: None,
                acknowledged: Some(ack),
                popup: None,
            })
            .await
            .map_err(|_| Error::Closed)?;
        done.await.map_err(|_| Error::Closed)
    }
    /// Number of queued messages plus the message currently being written.
    pub fn queue_depth(&self) -> usize {
        QUEUE_SIZE - self.sender.capacity()
            + usize::from(self.writing.active.load(Ordering::Relaxed))
    }

    pub(super) async fn wait_for_video_queue(&self, depth: usize) {
        loop {
            let finished = self.writing.finished.notified();
            if self.queue_depth() <= depth {
                return;
            }
            tokio::select! {
                _ = finished => {},
                _ = self.sender.closed() => return,
            }
        }
    }
}

/// Incremental receiver; cancelling `recv` preserves all consumed stream bytes.
pub struct MessageReceiver {
    reader: BoxRecvStream,
    decoder: MessageDecoder,
    lifetime: Arc<Lifetime>,
    control_ack: Option<MessageSender>,
    kind: ChannelKind,
    received_bytes: bool,
    orderly_finish: bool,
    replacement: Option<(u64, watch::Receiver<MigrationStatus>)>,
    tasks: std::sync::Weak<Tasks>,
}

impl Drop for MessageReceiver {
    fn drop(&mut self) {
        if self.received_bytes || self.kind == ChannelKind::Control {
            return;
        }
        let Some(tasks) = self.tasks.upgrade() else {
            return;
        };
        let mut reader = std::mem::replace(&mut self.reader, Box::new(tokio::io::empty()));
        let mut end = self.lifetime.end.subscribe();
        // Any peer record (or its EOF) proves that its session acceptor consumed
        // the preamble. Until then, retain this half instead of sending RESET.
        tasks.spawn(async move {
            if *end.borrow() != SessionEnd::Open {
                return;
            }
            let mut byte = [0];
            tokio::select! { _ = reader.read(&mut byte) => {}, _ = end.changed() => {} }
        });
    }
}

impl MessageReceiver {
    pub(super) fn allow_orderly_finish(&mut self) {
        self.orderly_finish = true;
    }
    pub(super) fn session_ending(&self) -> bool {
        self.lifetime.close_sent.load(Ordering::SeqCst)
            || *self.lifetime.end.borrow() != SessionEnd::Open
    }
    pub(super) fn video_generation(&self) -> u64 {
        self.replacement
            .as_ref()
            .map_or(0, |(generation, _)| *generation)
    }
    /// Receives authenticated raw tunnel bytes; None is an orderly stream half-close.
    pub async fn recv_raw(&mut self) -> Result<Option<Vec<u8>>> {
        let mut end = self.lifetime.end.subscribe();
        loop {
            if let Some(bytes) = self.decoder.next_raw()? {
                self.lifetime.received();
                if !bytes.is_empty() && self.lifetime.grants.borrow().contains(&Permission::Tunnel)
                {
                    self.lifetime.mark_active();
                }
                return Ok(Some(bytes));
            }
            if *end.borrow() != SessionEnd::Open {
                return Err(Error::Closed);
            }
            let mut chunk = [0; 8192];
            let read = tokio::select! {
                result = self.reader.read(&mut chunk) => result?,
                _ = end.changed() => return Err(Error::Closed),
            };
            if read == 0 {
                self.decoder.finish()?;
                return Ok(None);
            }
            self.received_bytes = true;
            self.lifetime
                .traffic
                .0
                .received
                .fetch_add(read as u64, Ordering::Relaxed);
            self.decoder.feed(&chunk[..read])?;
            self.lifetime.received();
        }
    }
    /// Receives one complete authenticated message, including automatic Close acknowledgement.
    pub async fn recv(&mut self) -> Result<SessionMessage> {
        let video_read = (self.kind == ChannelKind::Video).then(Instant::now);
        let mut result = self.recv_inner().await;
        if matches!(&result, Ok(SessionMessage { payload: Some(Payload::SystemResult(result)) }) if !result.success && result.error == "unavailable" && result.mac_addresses.is_empty())
            && matches!(
                self.kind,
                ChannelKind::File
                    | ChannelKind::Clipboard
                    | ChannelKind::Terminal
                    | ChannelKind::Tunnel
            )
        {
            result = Err(Error::Unavailable);
        }
        if self
            .replacement
            .as_ref()
            .is_some_and(|(generation, status)| *generation != status.borrow().generation)
        {
            result = Err(Error::ChannelReplaced);
        }
        if result.is_err()
            && self.control_ack.is_none()
            && self.lifetime.close_sent.load(Ordering::SeqCst)
        {
            return Err(Error::Closed);
        }
        if let Err(error) = &result
            && !matches!(
                error,
                Error::Closed | Error::ChannelReplaced | Error::EmptyChannel
            )
            && connection_critical(self.kind)
        {
            self.lifetime.fail(error);
        }
        if result.is_ok()
            && let Some(started) = video_read
        {
            self.lifetime.timings.video_read.record(started.elapsed());
        }
        result
    }
    async fn recv_inner(&mut self) -> Result<SessionMessage> {
        let mut end = self.lifetime.end.subscribe();
        loop {
            if self
                .replacement
                .as_ref()
                .is_some_and(|(generation, status)| *generation != status.borrow().generation)
            {
                return Err(Error::ChannelReplaced);
            }
            if let Some(message) = self.decoder.next_message()? {
                self.lifetime.received();
                self.lifetime.activity(&message, false);
                if let Some(Payload::Close(close)) = &message.payload {
                    if close.reason() == CloseReason::Unspecified {
                        return Err(Error::Protocol("invalid close reason"));
                    }
                    let mut close = close.clone();
                    if self.lifetime.media_host.load(Ordering::Relaxed) {
                        // A controller cannot name somebody else as the one who ended it.
                        close.disconnected_by = None;
                    }
                    let end = SessionEnd::from(&close);
                    self.lifetime.peer_close.send_replace(Some(close));
                    if let Some(migration) = &self.lifetime.migration {
                        migration.disable_recovery();
                    }
                    if !self.lifetime.close_sent.swap(true, Ordering::SeqCst)
                        && let Some(sender) = &self.control_ack
                    {
                        // Control receives are cancelled by the media driver's
                        // select loop. Once Close has been consumed, its echo
                        // must belong to an owned task rather than that receive.
                        let sender = sender.clone();
                        let close = message.clone();
                        let lifetime = self.lifetime.clone();
                        self.tasks
                            .upgrade()
                            .ok_or(Error::Closed)?
                            .spawn(async move {
                                let _ =
                                    tokio::time::timeout(CLOSE_TIMEOUT, sender.send_wait(close))
                                        .await;
                                lifetime.end(end);
                            });
                    } else {
                        self.lifetime.end(end);
                    }
                }
                return Ok(message);
            }
            if *end.borrow() != SessionEnd::Open {
                return Err(Error::Closed);
            }
            let mut chunk = [0; 8192];
            let read = tokio::select! {
                result = self.reader.read(&mut chunk) => result?,
                _ = end.changed() => return Err(Error::Closed),
                _ = self.lifetime.link.closed() => return Err(Error::Disconnected),
                _ = wait_replacement(&mut self.replacement) => return Err(Error::ChannelReplaced),
            };
            if read == 0 {
                self.decoder.finish()?;
                return Err(
                    if self.orderly_finish
                        || !self.received_bytes && self.kind != ChannelKind::Control
                    {
                        Error::EmptyChannel
                    } else {
                        Error::Disconnected
                    },
                );
            }
            self.received_bytes = true;
            self.lifetime
                .traffic
                .0
                .received
                .fetch_add(read as u64, Ordering::Relaxed);
            self.decoder.feed(&chunk[..read])?;
            self.lifetime.received();
        }
    }
}

/// An accepted encrypted feature channel.
pub type Channel = (ChannelKind, MessageSender, MessageReceiver);

// A cancelled opener must finish the preamble before closing its stream. In
// particular, dropping a transport half here can RESET unread preamble bytes.
struct OpenedStream {
    stream: Option<(BoundStream, MessageEncoder, MessageDecoder)>,
    tasks: std::sync::Weak<Tasks>,
    lifetime: Arc<Lifetime>,
}
impl Drop for OpenedStream {
    fn drop(&mut self) {
        let Some(((mut writer, mut reader, _), _, _)) = self.stream.take() else {
            return;
        };
        if let Some(tasks) = self.tasks.upgrade() {
            let mut end = self.lifetime.end.subscribe();
            tasks.spawn(async move {
                if *end.borrow() != SessionEnd::Open {
                    return;
                }
                let finish = async {
                    let send = writer.shutdown();
                    let mut sink = tokio::io::sink();
                    let receive = tokio::io::copy(&mut reader, &mut sink);
                    let _ = tokio::join!(send, receive);
                };
                tokio::select! { _ = finish => {}, _ = end.changed() => {} }
            });
        }
    }
}

fn make_channel(
    stream: BoundStream,
    encoder: MessageEncoder,
    decoder: MessageDecoder,
    kind: ChannelKind,
    lifetime: Arc<Lifetime>,
    tasks: &Arc<Tasks>,
) -> (MessageSender, MessageReceiver) {
    let (writer, reader, video_generation) = stream;
    let (sender, mut messages) = mpsc::channel::<Outgoing>(QUEUE_SIZE);
    let writing = Arc::new(WriteState::default());
    let tx = MessageSender {
        tunnel_ready: Arc::new(AtomicBool::new(false)),
        sender,
        kind,
        writing: writing.clone(),
    };
    let receiver = MessageReceiver {
        reader,
        decoder,
        lifetime: lifetime.clone(),
        control_ack: (kind == ChannelKind::Control).then(|| tx.clone()),
        kind,
        received_bytes: false,
        orderly_finish: false,
        replacement: (kind == ChannelKind::Video)
            .then(|| {
                lifetime.migration.as_ref().map(|migration| {
                    let status = migration.status();
                    let generation = video_generation.expect("video stream generation");
                    (generation, status)
                })
            })
            .flatten(),
        tasks: Arc::downgrade(tasks),
    };
    let video_generation = receiver
        .replacement
        .as_ref()
        .map(|(generation, _)| *generation);
    tasks.spawn(async move {
        let mut writer = writer;
        let mut encoder = encoder;
        let mut end = lifetime.end.subscribe();
        let run = async {
        loop {
            if *end.borrow() != SessionEnd::Open { return; }
            let mut outgoing = tokio::select! {
                message = messages.recv() => match message { Some(message) => message, None => { let _ = writer.shutdown().await; return; } },
                _ = end.changed() => return,
                _ = lifetime.link.closed() => {
                    if connection_critical(kind) && (kind == ChannelKind::Control || !lifetime.close_sent.load(Ordering::SeqCst)) { lifetime.fail(Error::Disconnected); }
                    return;
                }
            };
            writing.active.store(true, Ordering::Relaxed);
            let write_start = outgoing.popup.as_ref().map(|_| Instant::now());
            let write = async {
                if let Some(timing) = lifetime.video_timing.get()
                    && let Some(payload) = outgoing.message.as_mut().and_then(|m| m.payload.as_mut())
                {
                    match payload {
                        Payload::VideoFrame(frame) => {
                            if let Some(field) = &mut frame.timing {
                                field.send_started_us = Some(clock_us(timing.origin, Instant::now()));
                            }
                        }
                        Payload::VideoClockReply(reply) => {
                            reply.send_started_us = clock_us(timing.origin, Instant::now());
                        }
                        _ => {}
                    }
                }
                let records = match (&outgoing.message, &outgoing.raw) {
                    (Some(message), _) => encoder.encode(message)?,
                    (_, Some(bytes)) => encoder.encode_raw(bytes)?,
                    _ => Vec::new(),
                };
                let _write = match kind {
                    ChannelKind::Control => Some(lifetime.timings.control_write.start()),
                    ChannelKind::Video => Some(lifetime.timings.video_write.start()),
                    _ => None,
                };
                for record in records {
                    writer.write_all(&record).await?;
                    lifetime.traffic.0.sent.fetch_add(record.len() as u64, Ordering::Relaxed);
                }
                writer.flush().await?;
                if outgoing.message.is_none() && outgoing.raw.is_none() { writer.shutdown().await?; }
                Ok::<_, Error>(())
            };
            let result = tokio::select! {
                result = write => result,
                _ = end.changed() => return,
                _ = lifetime.link.closed() => Err(Error::Disconnected),
            };
            writing.active.store(false, Ordering::Relaxed);
            if kind == ChannelKind::Video { writing.finished.notify_waiters(); }
            if let Err(error) = result {
                let replaced = video_generation.is_some_and(|generation| lifetime.migration.as_ref().is_some_and(|migration| migration.status().borrow().generation != generation));
                if !replaced && connection_critical(kind) && (kind == ChannelKind::Control || !lifetime.close_sent.load(Ordering::SeqCst)) { lifetime.fail(error); }
                return;
            }
            if let (Some(popup), Some(write_start), Some(Payload::VideoFrame(frame))) = (
                outgoing.popup.as_deref(), write_start,
                outgoing.message.as_ref().and_then(|message| message.payload.as_ref()),
            ) {
                let sent = Instant::now();
                tracing::info!(
                    stream_id = frame.display_id, pts_us = frame.pts_us,
                    sample_us = uptime_us(popup.1.sample),
                    encode_queued_us = uptime_us(popup.1.encode_queued),
                    encode_started_us = uptime_us(popup.1.encode_started),
                    encoded_us = uptime_us(popup.1.encoded),
                    video_queued_us = uptime_us(popup.0),
                    write_started_us = uptime_us(write_start),
                    sent_us = uptime_us(sent),
                    "app view popup video sent"
                );
            }
            if let Some(message) = &outgoing.message { lifetime.activity(message, true); }
            if outgoing.raw.as_ref().is_some_and(|bytes| !bytes.is_empty()) && lifetime.grants.borrow().contains(&Permission::Tunnel) { lifetime.mark_active(); }
            let finished = outgoing.message.is_none() && outgoing.raw.is_none();
            if let Some(ack) = outgoing.acknowledged { let _ = ack.send(()); }
            if finished { return; }
            if lifetime.migration.is_some() { tokio::task::yield_now().await; }
        }
        };
        run.await;
        if matches!(*lifetime.end.borrow(), SessionEnd::Closed(_) | SessionEnd::DisconnectedBy(_)) {
            // Keep stream halves alive until the close initiator receives the ack.
            // Dropping an unfinished transport half sends RESET and can erase it.
            lifetime.link.closed().await;
        }
    });
    (tx, receiver)
}

/// Encrypted streams and datagrams over an already established Link.
pub struct SecureSession {
    pub(crate) info: SessionInfo,
    pub(super) incoming_hello: Option<Box<kd_proto::v1::Hello>>,
    near_peer_address: Option<Option<std::net::SocketAddr>>,
    near_path: Option<watch::Receiver<MigrationStatus>>,
    near_authenticated: AtomicBool,
    pub(crate) ready: Option<SessionReady>,
    channels: Arc<Mutex<Channels>>,
    datagram_sender: Mutex<DatagramSealer>,
    datagram_receiver: Mutex<DatagramOpener>,
    datagram_read: tokio::sync::Mutex<()>,
    incoming: tokio::sync::Mutex<mpsc::Receiver<Channel>>,
    open: Arc<tokio::sync::Mutex<()>>,
    control: MessageSender,
    control_receive: tokio::sync::Mutex<ControlReceive>,
    lifetime: Arc<Lifetime>,
    tasks: Arc<Tasks>,
    pub(crate) events: broadcast::Sender<SessionEvent>,
    grants: watch::Sender<Vec<Permission>>,
    windows_epoch: AtomicU64,
    switch: Option<(mpsc::Sender<ControlSwitch>, SwitchChannel)>,
    second_screen: Option<(
        mpsc::Sender<SecondScreenMessage>,
        super::SecondScreenChannel,
    )>,
}

enum ControlReceive {
    Direct(Box<MessageReceiver>),
    Running {
        incoming: mpsc::Receiver<Result<SessionMessage>>,
        samples: watch::Receiver<Option<RttSample>>,
    },
}

impl ControlReceive {
    async fn recv(&mut self) -> Result<SessionMessage> {
        match self {
            Self::Direct(stream) => stream.recv().await,
            Self::Running { incoming, .. } => incoming.recv().await.ok_or(Error::Closed)?,
        }
    }
}

#[derive(Clone, Copy)]
pub(super) struct RttSample {
    pub(super) generation: u64,
    pub(super) rtt: Duration,
}

pub(super) fn take_rtt(
    samples: &mut watch::Receiver<Option<RttSample>>,
    generation: u64,
) -> Option<Duration> {
    if !samples.has_changed().unwrap_or(false) {
        return None;
    }
    samples
        .borrow_and_update()
        .filter(|sample| sample.generation == generation)
        .map(|sample| sample.rtt)
}

struct PendingPing<'a> {
    nonce: u64,
    sent: Instant,
    deadline: Instant,
    _wait: Measurement<'a>,
}

/// How long a connected path may stay silent before it is given up.
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(15);
/// The same after an explicit check, when the path may have died while the process was suspended.
const CHECK_TIMEOUT: Duration = Duration::from_secs(3);

async fn drive_control(
    stream: &mut MessageReceiver,
    control: &mpsc::Sender<Result<SessionMessage>>,
    switch: Option<mpsc::Sender<ControlSwitch>>,
    rtt: watch::Sender<Option<RttSample>>,
) -> Result<()> {
    let lifetime = stream.lifetime.clone();
    let sender = stream.control_ack.as_ref().expect("control sender").clone();
    let mut ended = lifetime.end.subscribe();
    let mut path = lifetime.migration.as_ref().map(|link| link.status());
    let mut generation = path.as_ref().map_or(0, |status| status.borrow().generation);
    let started = Instant::now();
    let mut ping: Option<PendingPing<'_>> = None;
    let mut timeout = HEARTBEAT_TIMEOUT;
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    while *ended.borrow() == SessionEnd::Open {
        tokio::select! {
            _ = ended.changed() => return Ok(()),
            _ = async {
                match &lifetime.migration {
                    Some(migration) => migration.check_requested().await,
                    None => std::future::pending().await,
                }
            } => {
                timeout = CHECK_TIMEOUT;
                if let Some(pending) = &mut ping {
                    pending.deadline = pending.deadline.min(Instant::now() + timeout);
                }
                tick.reset_immediately();
            }
            status = super::migration::next_status(&mut path) => {
                ping = None;
                if generation != status.generation {
                    generation = status.generation;
                    rtt.send_replace(None);
                }
            }
            _ = tick.tick() => {
                if lifetime.close_sent.load(Ordering::SeqCst)
                    || path.as_ref().is_some_and(|status| !status.borrow().connected)
                {
                    continue;
                }
                if let Some(pending) = &ping {
                    if Instant::now() > pending.deadline {
                        if let Some(migration) = &lifetime.migration {
                            migration.heartbeat_timed_out(generation);
                            ping = None;
                        } else {
                            return Err(Error::Timeout);
                        }
                    }
                } else {
                    let sent = Instant::now();
                    let nonce = sent.duration_since(started).as_micros() as u64;
                    let wait = lifetime.timings.heartbeat.start();
                    sender.send(message(Payload::Ping(Ping { timestamp_us: nonce, ..Default::default() }))).await?;
                    ping = Some(PendingPing { nonce, sent, deadline: sent + timeout, _wait: wait });
                    timeout = HEARTBEAT_TIMEOUT;
                }
            }
            envelope = stream.recv() => {
                let envelope = envelope?;
                match envelope.payload {
                    Some(Payload::Ping(ping)) => {
                        if !lifetime.close_sent.load(Ordering::SeqCst) {
                            let payload = match lifetime.video_timing.get() {
                                Some(timing) if lifetime.role == Role::Device => {
                                    Payload::VideoClockReply(VideoClockReply {
                                        timestamp_us: ping.timestamp_us,
                                        received_us: clock_us(timing.origin, Instant::now()),
                                        send_started_us: 0,
                                    })
                                }
                                _ => Payload::Pong(Pong { timestamp_us: ping.timestamp_us }),
                            };
                            sender.send(message(payload)).await?;
                        }
                    }
                    // A forwarding carrier can use the heartbeat RTT without video timing state.
                    Some(payload @ (Payload::Pong(Pong { timestamp_us }) | Payload::VideoClockReply(VideoClockReply { timestamp_us, .. })))
                        if ping.as_ref().is_some_and(|pending| pending.nonce == timestamp_us)
                            && (matches!(payload, Payload::Pong(_)) || lifetime.role == Role::Controller) =>
                    {
                        let pending = ping.take().expect("matching heartbeat");
                        if path.as_ref().is_none_or(|status| status.borrow().generation == generation) {
                            let received = Instant::now();
                            let elapsed = received.duration_since(pending.sent);
                            if let Payload::VideoClockReply(reply) = payload
                                && let Some(timing) = lifetime.video_timing.get()
                                && let Some(measurement) = &timing.measurement
                            {
                                measurement.clock_reply(timing.origin, generation, pending.sent, received, reply);
                            }
                            if lifetime.role == Role::Controller && let Some(migration) = &lifetime.migration {
                                migration.record_rtt(generation, elapsed);
                            }
                            rtt.send_replace(Some(RttSample { generation, rtt: elapsed }));
                        }
                    }
                    Some(Payload::VideoClockReply(_)) => {}
                    // Queue a switch message before a Close read after it ends the
                    // session. The switch receiver drains its queue before the end.
                    Some(Payload::ControlSwitch(value)) if switch.is_some() => {
                        let _ = switch.as_ref().expect("negotiated switch").try_send(value);
                    }
                    _ => {
                        let closing = matches!(envelope.payload, Some(Payload::Close(_)));
                        tokio::select! {
                            result = control.send(Ok(envelope)) => result.map_err(|_| Error::Closed)?,
                            _ = ended.changed() => return Ok(()),
                        }
                        if closing { return Ok(()); }
                    }
                }
            }
        }
    }
    Ok(())
}

/// Ordered role-switch messages on an authenticated, negotiated Control stream.
#[derive(Clone)]
pub struct SwitchChannel {
    send: MessageSender,
    receive: Arc<tokio::sync::Mutex<mpsc::Receiver<ControlSwitch>>>,
    end: watch::Receiver<SessionEnd>,
}

/// A proven controller handshake with its unused Control stream and record keys.
#[doc(hidden)]
pub struct ControllerHandoff {
    control: (BoxSendStream, BoxRecvStream),
    peer: Vec<u8>,
    keys: zeroize::Zeroizing<[u8; 96]>,
}

impl ControllerHandoff {
    /// Delivers the session context to the authenticated local desktop once.
    pub async fn deliver(
        self,
        local_control: &mut BoxSendStream,
    ) -> Result<(BoxSendStream, BoxRecvStream)> {
        write_handshake(local_control, &self.peer).await?;
        local_control.write_all(self.keys.as_ref()).await?;
        local_control.flush().await?;
        Ok(self.control)
    }
}

impl SwitchChannel {
    /// Flushes a role-switch message to the encrypted stream.
    pub async fn send(&self, value: ControlSwitch) -> Result<()> {
        self.send
            .send_wait(message(Payload::ControlSwitch(value)))
            .await
    }

    /// Receives the next message or returns when the original session ends.
    pub async fn recv(&self) -> Result<ControlSwitch> {
        let mut receive = self.receive.lock().await;
        let mut end = self.end.clone();
        tokio::select! {
            biased;
            value = receive.recv() => value.ok_or(Error::Closed),
            _ = end.wait_for(|state| *state != SessionEnd::Open) => Err(Error::Closed),
        }
    }
}

impl SecureSession {
    /// Performs bounded Noise XX, then reuses the first physical stream as Control zero.
    pub async fn establish(
        link: Box<dyn Link>,
        role: Role,
        identity: SessionIdentity<'_>,
        expected_peer: ExpectedPeer<'_>,
        known_peers: &mut impl KnownPeers,
    ) -> Result<Self> {
        Self::establish_with_offer(link, role, identity, expected_peer, known_peers, None).await
    }

    /// Offers native recovery framing, retaining original framing if the offer is declined.
    pub async fn establish_resumable(
        link: Box<dyn Link>,
        role: Role,
        identity: SessionIdentity<'_>,
        expected_peer: ExpectedPeer<'_>,
        known_peers: &mut impl KnownPeers,
        preference: PathPreference,
    ) -> Result<Self> {
        Self::establish_with_offer(
            link,
            role,
            identity,
            expected_peer,
            known_peers,
            Some(preference),
        )
        .await
    }

    async fn establish_with_offer(
        link: Box<dyn Link>,
        role: Role,
        identity: SessionIdentity<'_>,
        expected_peer: ExpectedPeer<'_>,
        known_peers: &mut impl KnownPeers,
        resumable: Option<PathPreference>,
    ) -> Result<Self> {
        let link: Arc<dyn Link> = Arc::from(link);
        let mut guard = CancellationGuard(Some(link.clone()));
        let result = tokio::time::timeout(
            Duration::from_secs(10),
            Self::establish_inner(
                link.clone(),
                role,
                identity,
                expected_peer,
                known_peers,
                resumable,
            ),
        )
        .await
        .map_err(|_| Error::Timeout)
        .and_then(|result| result);
        if result.is_err() {
            link.close("handshake failed");
        }
        guard.disarm();
        result
    }

    async fn establish_inner(
        link: Arc<dyn Link>,
        role: Role,
        identity: SessionIdentity<'_>,
        expected: ExpectedPeer<'_>,
        known_peers: &mut impl KnownPeers,
        resumable: Option<PathPreference>,
    ) -> Result<Self> {
        let local = identity.key.public_identity();
        let mut label = PeerLabel {
            id: identity.id.into(),
            name: identity.name.into(),
        }
        .encode()?;
        if resumable.is_some() {
            label.extend_from_slice(b"\0KDM1");
        }
        let mut handshake = match role {
            Role::Controller => SessionHandshake::initiator(identity.key, expected.public_key)?,
            Role::Device => SessionHandshake::responder(identity.key)?,
        };
        let (mut writer, mut reader) = match role {
            Role::Controller => link.open_stream().await?,
            Role::Device => link.accept_stream().await?,
        };
        let remote_label = match role {
            Role::Controller => {
                let offer = if resumable.is_some() {
                    b"KDM1".as_slice()
                } else {
                    &[]
                };
                controller_noise(&mut handshake, &mut writer, &mut reader, offer, &label).await?
            }
            Role::Device => {
                let offer = handshake.read_message(&read_handshake(&mut reader).await?)?;
                if !offer.is_empty() && offer != b"KDM1" {
                    return Err(Error::Protocol("unexpected public handshake payload"));
                }
                // An original-format initiator receives an original-format label,
                // including clients whose label decoder predates migration support.
                if offer.is_empty() && resumable.is_some() {
                    label.truncate(label.len() - 5);
                }
                write_handshake(&mut writer, &handshake.write_message(&label)?).await?;
                handshake.read_message(&read_handshake(&mut reader).await?)?
            }
        };
        let established = handshake.finish()?;
        let peer = established.peer_identity();
        if let Some(expected) = expected.public_key
            && expected != peer
        {
            return Err(kd_crypto::Error::PeerKeyMismatch {
                expected,
                presented: peer,
            }
            .into());
        }
        let migration_agreed = resumable.is_some() && remote_label.ends_with(b"\0KDM1");
        let remote_label = PeerLabel::decode(&remote_label)?;
        if !expected.id.is_empty() && remote_label.id != expected.id {
            return Err(Error::Protocol("peer device ID mismatch"));
        }
        let tofu = kd_crypto::check_tofu(known_peers, &remote_label.id, peer)?;
        let info = SessionInfo {
            role,
            local_identity: local,
            peer_identity: peer,
            peer: remote_label,
            sas: established.sas(),
            handshake_hash: *established.handshake_hash(),
            tofu,
        };
        Self::start_channels(
            link,
            info,
            established,
            (writer, reader),
            resumable.filter(|_| migration_agreed),
        )
        .await
    }

    /// Performs the controller handshake using a service-owned device identity.
    /// The authenticated local transport receives fresh session keys and continues on its Control stream.
    #[doc(hidden)]
    pub async fn prepare_controller_handoff(
        remote: &dyn Link,
        identity: SessionIdentity<'_>,
        expected: ExpectedPeer<'_>,
    ) -> Result<ControllerHandoff> {
        if expected.public_key.is_none() {
            return Err(Error::Protocol("controller handoff requires a pinned peer"));
        }
        let mut handshake = SessionHandshake::initiator(identity.key, expected.public_key)?;
        let label = PeerLabel {
            id: identity.id.into(),
            name: identity.name.into(),
        }
        .encode()?;
        let (mut send, mut receive) = remote.open_stream().await?;
        let peer = controller_noise(&mut handshake, &mut send, &mut receive, &[], &label).await?;
        let peer_label = PeerLabel::decode(&peer)?;
        if !expected.id.is_empty() && peer_label.id != expected.id {
            return Err(Error::Protocol("peer device ID mismatch"));
        }
        let keys = handshake.into_controller_handoff()?;
        Ok(ControllerHandoff {
            control: (send, receive),
            peer,
            keys,
        })
    }

    /// Adopts the new Control stream and one-time record context from a trusted local service.
    #[doc(hidden)]
    pub async fn adopt_controller(
        link: Box<dyn Link>,
        (send, mut receive): (BoxSendStream, BoxRecvStream),
        local_identity: PublicIdentity,
        peer_identity: PublicIdentity,
        known_peers: &mut impl KnownPeers,
    ) -> Result<Self> {
        let link: Arc<dyn Link> = Arc::from(link);
        let mut guard = CancellationGuard::new(link.clone());
        let peer = PeerLabel::decode(&read_handshake(&mut receive).await?)?;
        let mut keys = zeroize::Zeroizing::new([0; 96]);
        receive.read_exact(keys.as_mut()).await?;
        let established = EstablishedSession::from_controller_handoff(peer_identity, keys);
        let info = SessionInfo {
            role: Role::Controller,
            local_identity,
            peer_identity,
            tofu: kd_crypto::check_tofu(known_peers, &peer.id, peer_identity)?,
            peer,
            sas: established.sas(),
            handshake_hash: *established.handshake_hash(),
        };
        let result = Self::start_channels(link, info, established, (send, receive), None).await;
        guard.disarm();
        result
    }

    async fn start_channels(
        mut link: Arc<dyn Link>,
        info: SessionInfo,
        established: EstablishedSession,
        (mut writer, mut reader): (BoxSendStream, BoxRecvStream),
        migration: Option<PathPreference>,
    ) -> Result<Self> {
        let role = info.role;
        let (mut channels, mut encoder, mut decoder) = Channels::new(established)?;
        let counters = TrafficCounters::default();
        let migration = if let Some(preference) = migration {
            let material = zeroize::Zeroizing::new(channels.recovery_material()?);
            let material = if role == Role::Controller {
                write_handshake(&mut writer, &encoder.seal_setup(&material)?).await?;
                material
            } else {
                let recovered = zeroize::Zeroizing::new(
                    decoder.open_setup(&read_handshake(&mut reader).await?)?,
                );
                if recovered.len() != material.len() {
                    return Err(Error::Protocol("invalid recovery material"));
                }
                recovered
            };
            let path_probe_record = if role == Role::Device {
                let record = encoder.seal_setup(&[])?;
                counters.sent.store(record.len() as u64, Ordering::Relaxed);
                Some(record)
            } else {
                None
            };
            let (migration, send, recv) = MigratingLink::new(
                link.clone(),
                role,
                info.handshake_hash,
                &material,
                (writer, reader),
                preference,
                path_probe_record,
            )?;
            writer = send;
            reader = recv;
            link = migration.clone();
            Some(migration)
        } else {
            None
        };
        let (datagram_sender, datagram_receiver) = channels.datagrams()?;
        let channels = Arc::new(Mutex::new(channels));
        let (events, _) = broadcast::channel(32);
        let lifetime = Arc::new(Lifetime {
            link,
            migration,
            end: watch::channel(SessionEnd::Open).0,
            peer_close: watch::channel(None).0,
            disconnected_by: OnceLock::new(),
            local_close: watch::channel(None).0,
            close_sent: AtomicBool::new(false),
            events: events.clone(),
            traffic: SessionTraffic(Arc::new(counters)),
            timings: Timings::default(),
            video_timing: OnceLock::new(),
            received: Mutex::new(tokio::time::Instant::now()),
            grants: watch::channel(Vec::new()).0,
            #[cfg(feature = "audio")]
            voice_epoch: AtomicU64::new(0),
            activity: Mutex::new(super::health::ActivityThrottle::default()),
            active_at: Mutex::new(tokio::time::Instant::now()),
            role,
            media_host: AtomicBool::new(role == Role::Device),
        });
        let tasks = Arc::new(Tasks::new());
        let (control, control_receive) = make_channel(
            (writer, reader, None),
            encoder,
            decoder,
            ChannelKind::Control,
            lifetime.clone(),
            &tasks,
        );
        let (accepted, incoming) = mpsc::channel(16);
        let registry = Arc::downgrade(&tasks);
        let crypto = channels.clone();
        let life = lifetime.clone();
        tasks.spawn(async move {
            let accept = async {
                loop {
                    let (writer, mut reader, video_generation) =
                        if let Some(migration) = &life.migration {
                            migration.accept_channel().await?
                        } else {
                            let (send, recv) = life.link.accept_stream().await?;
                            (send, recv, None)
                        };
                    let mut bytes = [0; 12];
                    match read_preamble(&mut reader, &mut bytes, &life, video_generation).await {
                        Err(Error::ChannelReplaced) => continue,
                        result => result?,
                    }
                    let pair = crypto
                        .lock()
                        .expect("channel keys poisoned")
                        .accept(bytes)?;
                    let Some((kind, encoder, decoder)) = pair else {
                        drop((writer, reader));
                        continue;
                    };
                    if life.migration.is_some()
                        && (kind == ChannelKind::Video) != video_generation.is_some()
                    {
                        return Err(Error::Protocol("stream class does not match channel"));
                    }
                    let Some(tasks) = registry.upgrade() else {
                        return Ok::<_, Error>(());
                    };
                    let (sender, receiver) = make_channel(
                        (writer, reader, video_generation),
                        encoder,
                        decoder,
                        kind,
                        life.clone(),
                        &tasks,
                    );
                    drop(tasks);
                    accepted
                        .send((kind, sender, receiver))
                        .await
                        .map_err(|_| Error::Closed)?;
                }
            };
            let mut end = life.end.subscribe();
            tokio::select! {
                result = accept => { if let Err(error) = result { life.fail(error); } },
                _ = end.changed() => {},
                _ = life.link.closed() => life.fail(Error::Disconnected),
            }
        });
        Ok(Self {
            info,
            incoming_hello: None,
            near_peer_address: None,
            near_path: None,
            near_authenticated: AtomicBool::new(false),
            ready: None,
            channels,
            datagram_sender: Mutex::new(datagram_sender),
            datagram_receiver: Mutex::new(datagram_receiver),
            datagram_read: tokio::sync::Mutex::new(()),
            incoming: tokio::sync::Mutex::new(incoming),
            open: Arc::new(tokio::sync::Mutex::new(())),
            control,
            control_receive: tokio::sync::Mutex::new(ControlReceive::Direct(Box::new(
                control_receive,
            ))),
            grants: lifetime.grants.clone(),
            windows_epoch: AtomicU64::new(0),
            lifetime,
            tasks,
            events,
            switch: None,
            second_screen: None,
        })
    }

    /// Identity proof, SAS and TOFU outcome.
    pub fn info(&self) -> &SessionInfo {
        &self.info
    }

    /// Uses the network authentication context delivered by an authenticated local service.
    /// The local encrypted carrier retains independent keys and stream counters.
    #[doc(hidden)]
    pub fn adopt_near_identity(&mut self, info: SessionInfo) -> Result<()> {
        if self.ready.is_some() || self.transport_role() != info.role {
            return Err(Error::Protocol("invalid near session handoff"));
        }
        self.info = info;
        Ok(())
    }

    /// Records the network peer address of the authenticated handoff.
    #[doc(hidden)]
    pub fn set_near_peer_address(&mut self, address: Option<std::net::SocketAddr>) {
        self.near_peer_address = Some(address);
    }

    /// Returns the network peer, excluding any local handoff carrier.
    pub fn network_peer_address(&self) -> Option<std::net::SocketAddr> {
        self.near_peer_address
            .unwrap_or_else(|| self.metrics().peer_addr)
    }

    /// Supplies path changes over the authenticated local handoff channel.
    #[doc(hidden)]
    pub fn set_near_path(&mut self, path: watch::Receiver<MigrationStatus>) {
        self.near_path = Some(path);
    }

    pub(super) fn authenticate_near_carrier(&self) {
        self.near_authenticated.store(true, Ordering::Release);
    }
    /// Authorization and negotiation, available after authentication.
    pub fn ready(&self) -> Option<&SessionReady> {
        self.ready.as_ref()
    }
    /// Subscribes to subsequent events. Current state remains available through accessors.
    pub fn subscribe(&self) -> broadcast::Receiver<SessionEvent> {
        self.events.subscribe()
    }
    /// Time since any peer stream or datagram bytes arrived.
    pub fn receive_age(&self) -> Duration {
        self.lifetime
            .received
            .lock()
            .expect("receive clock poisoned")
            .elapsed()
    }
    /// Last authorized controller activity; video and keepalives never advance it.
    pub fn last_activity(&self) -> tokio::time::Instant {
        *self
            .lifetime
            .active_at
            .lock()
            .expect("activity clock poisoned")
    }
    pub(super) fn mark_active(&self) {
        self.lifetime.mark_active();
    }
    /// Current transport measurements.
    pub fn metrics(&self) -> LinkMetrics {
        self.lifetime.link.metrics()
    }
    pub(super) fn quic_path_stats(&self) -> Option<QuicPathStats> {
        self.lifetime.link.quic_path_stats()
    }

    pub(super) fn timings(&self) -> &Timings {
        &self.lifetime.timings
    }

    pub(super) fn video_timing(&self) -> Option<&SessionVideoTiming> {
        self.lifetime.video_timing.get()
    }

    pub(super) fn take_diagnostics(&self) -> SessionDiagnostics {
        let path_generation = self
            .migration_status()
            .map_or(0, |status| status.borrow().generation);
        let timings = self.timings();
        let link = self.metrics();
        SessionDiagnostics {
            path_generation,
            local_addr: link.local_addr,
            peer_addr: link.peer_addr,
            quic: self.quic_path_stats(),
            heartbeat_max: timings.heartbeat.take_max(),
            video_read_max: timings.video_read.take_max(),
            decode_max: timings.decode.take_max(),
            decode_pending_max_frames: timings.decode_pending.take_max(),
            encode_max: timings.encode.take_max(),
            video_write_max: timings.video_write.take_max(),
            control_write_max: timings.control_write.take_max(),
            video_measurement: self
                .video_timing()
                .and_then(|timing| timing.measurement.clone()),
            game_mode_control: None,
            second_screen_pen: None,
            video_presentation: None,
        }
    }
    /// Control sender; authentication messages are driven by the authentication methods.
    pub fn control_sender(&self) -> MessageSender {
        self.control.clone()
    }

    /// Waits for the device's authenticated pre-selection probe capability.
    pub async fn peer_supports_path_probe(&self) -> bool {
        if self.info.role == Role::Controller
            && let Some(migration) = &self.lifetime.migration
        {
            return migration.peer_supports_path_probe().await;
        }
        false
    }

    /// Records the controller's selected address class before authentication.
    pub fn set_initial_path_preference(&self, preference: PathPreference) {
        if let Some(migration) = &self.lifetime.migration {
            migration.set_initial_preference(preference);
        }
    }

    /// Starts control keepalives after authentication, including while the host prepares its desktop.
    /// The session driver reuses this task when it starts.
    pub async fn start_keepalive(&self) {
        self.start_heartbeat().await;
    }

    pub(super) async fn start_heartbeat(&self) -> watch::Receiver<Option<RttSample>> {
        let mut receiver = self.control_receive.lock().await;
        if let ControlReceive::Running { samples, .. } = &*receiver {
            return samples.clone();
        }
        let (control, incoming) = mpsc::channel(16);
        let (rtt, samples) = watch::channel(None);
        let running = ControlReceive::Running {
            incoming,
            samples: samples.clone(),
        };
        let ControlReceive::Direct(mut stream) = std::mem::replace(&mut *receiver, running) else {
            unreachable!("control receiver was already checked");
        };
        let switch = self.switch.as_ref().map(|(incoming, _)| incoming.clone());
        self.tasks.spawn(async move {
            if let Err(error) = drive_control(&mut stream, &control, switch, rtt).await {
                let _ = control.send(Err(error)).await;
            }
            drop(control);
            // Keep the receive half alive while an authenticated Close echo
            // drains. Dropping it early can reset the shared transport stream.
            stream.lifetime.link.closed().await;
            drop(stream);
        });
        samples
    }
    /// Waits for the dedicated host's startup result before starting the viewer driver.
    pub async fn recv_second_screen_startup(&self) -> Result<kd_proto::v1::SecondScreenState> {
        use kd_proto::v1::second_screen_message::Payload as ScreenPayload;
        if self.second_screen.is_none() {
            return Err(Error::Protocol("second screen control was not negotiated"));
        }
        self.start_keepalive().await;
        let mut receiver = self.control_receive.lock().await;
        let ControlReceive::Running { incoming, .. } = &mut *receiver else {
            return Err(Error::Closed);
        };
        let envelope = tokio::time::timeout(Duration::from_secs(30), incoming.recv())
            .await
            .map_err(|_| Error::Timeout)?
            .ok_or(Error::Closed)??;
        match envelope.payload {
            Some(Payload::SecondScreen(SecondScreenMessage {
                payload: Some(ScreenPayload::State(state)),
            })) => Ok(state),
            Some(Payload::Close(_)) => Err(Error::Closed),
            _ => Err(Error::Protocol("expected second screen startup result")),
        }
    }

    /// Receives Control without losing partial bytes if cancelled by `select!`.
    pub async fn recv_control(&self) -> Result<SessionMessage> {
        let mut reader = self.control_receive.lock().await;
        loop {
            let envelope = reader.recv().await?;
            match (&self.switch, envelope.payload) {
                (Some((incoming, _)), Some(Payload::ControlSwitch(value))) => {
                    let _ = incoming.try_send(value);
                }
                (_, Some(Payload::SecondScreen(value))) => {
                    let (incoming, _) = self
                        .second_screen
                        .as_ref()
                        .ok_or(Error::Protocol("second screen control was not negotiated"))?;
                    incoming
                        .try_send(value)
                        .map_err(|_| Error::Protocol("second screen control queue full"))?;
                }
                (_, payload) => return Ok(SessionMessage { payload }),
            }
        }
    }

    pub(super) async fn recv_control_envelope(&self) -> Result<SessionMessage> {
        self.control_receive.lock().await.recv().await
    }

    /// Role-switch channel available only when both authenticated peers advertised it.
    pub fn switch_channel(&self) -> Option<SwitchChannel> {
        self.switch.as_ref().map(|(_, channel)| channel.clone())
    }
    /// Companion or dedicated display signalling, when negotiated.
    pub fn second_screen_channel(&self) -> Option<super::SecondScreenChannel> {
        self.second_screen
            .as_ref()
            .map(|(_, channel)| channel.clone())
    }

    /// Binds an authorized deferred cast to the virtual display prepared for it.
    pub fn set_second_screen_cast_display(&mut self, display_id: String) {
        if let Some(cast) = self.ready.as_mut().and_then(|ready| ready.cast.as_mut())
            && cast.request.second_screen.is_some()
        {
            cast.request.display_id = Some(display_id);
        }
    }

    /// Current authenticated close or abnormal disconnect.
    pub fn end(&self) -> SessionEnd {
        self.lifetime.end.borrow().clone()
    }
    pub(super) fn is_closing(&self) -> bool {
        self.lifetime.close_sent.load(Ordering::SeqCst)
            || self.lifetime.link.closed().now_or_never().is_some()
    }
    /// A cancellation-safe session end subscription.
    pub fn ended(&self) -> watch::Receiver<SessionEnd> {
        self.lifetime.end.subscribe()
    }
    pub(super) fn peer_close(&self) -> watch::Receiver<Option<Close>> {
        self.lifetime.peer_close.subscribe()
    }
    /// Why this side closed the session, even if the peer could no longer be told.
    pub fn local_close(&self) -> watch::Receiver<Option<CloseReason>> {
        self.lifetime.local_close.subscribe()
    }
    /// Waits for the current physical transport to close, even during session recovery.
    pub async fn physical_link_closed(&self) {
        if let Some(migration) = &self.lifetime.migration {
            migration.physical_closed().await;
        } else {
            self.lifetime.link.closed().await;
        }
    }
    /// Number of owned I/O tasks; zero after `shutdown`.
    pub fn active_tasks(&self) -> usize {
        self.tasks.active.load(Ordering::SeqCst)
            + self
                .lifetime
                .migration
                .as_ref()
                .map_or(0, |migration| migration.active_tasks())
    }

    /// Returns the recovery capability only after user authentication has completed.
    pub fn recovery_handle(&self) -> Option<RecoveryHandle> {
        if self.ready.is_none() && !self.near_authenticated.load(Ordering::Acquire) {
            return None;
        }
        self.lifetime
            .migration
            .as_ref()
            .map(|migration| migration.handle())
    }

    /// Watches the network path of this session, including a service-owned path.
    pub fn migration_status(&self) -> Option<watch::Receiver<MigrationStatus>> {
        if let Some(path) = &self.near_path {
            return Some(path.clone());
        }
        self.lifetime
            .migration
            .as_ref()
            .map(|migration| migration.status())
    }
    pub(crate) fn cancellation_guard(&self) -> CancellationGuard {
        CancellationGuard(Some(self.lifetime.link.clone()))
    }

    /// Opens a stream and writes its complete preamble before returning.
    /// Cancellation finishes opening in an owned task, then gracefully closes
    /// only that stream. It never cancels another channel or the session.
    pub async fn open_channel(
        &self,
        kind: ChannelKind,
    ) -> Result<(MessageSender, MessageReceiver)> {
        if !super::media::channel_enabled(kind) {
            return Err(Error::Unsupported("channel"));
        }
        if matches!(self.info.tofu, TofuResult::Changed { .. }) {
            return Err(Error::PermissionDenied);
        }
        let windows_epoch = (self.info.role == Role::Controller
            && core::windows_session_bound_channel(kind)
            && self.ready().is_some_and(|ready| {
                ready
                    .negotiated
                    .features
                    .contains(&kd_proto::v1::Feature::WindowsSessions)
            }))
        .then(|| self.windows_epoch.load(Ordering::Acquire));
        let opening = self.open.clone().lock_owned().await;
        if self.end() != SessionEnd::Open {
            return Err(Error::Closed);
        }
        let channels = self.channels.clone();
        let lifetime = self.lifetime.clone();
        let tasks = Arc::downgrade(&self.tasks);
        let (send, receive) = oneshot::channel();
        self.tasks.spawn(async move {
            let _opening = opening;
            let result: Result<OpenedStream> = async {
                loop {
                    let (preamble, encoder, decoder) =
                        channels.lock().expect("channel keys poisoned").open(kind)?;
                    let (mut writer, reader, generation) =
                        if let Some(migration) = &lifetime.migration {
                            migration.open_channel(kind == ChannelKind::Video).await?
                        } else {
                            let (writer, reader) = lifetime.link.open_stream().await?;
                            (writer, reader, None)
                        };
                    let written = async {
                        writer.write_all(preamble.as_bytes()).await?;
                        writer.flush().await
                    }
                    .await;
                    if generation.is_some_and(|generation| {
                        lifetime.migration.as_ref().is_some_and(|migration| {
                            migration.status().borrow().generation != generation
                        })
                    }) {
                        continue;
                    }
                    written?;
                    return Ok(OpenedStream {
                        stream: Some(((writer, reader, generation), encoder, decoder)),
                        tasks,
                        lifetime: lifetime.clone(),
                    });
                }
            }
            .await;
            if kind != ChannelKind::Presence
                && let Err(error) = &result
            {
                lifetime.fail(error);
            }
            let _ = send.send(result);
        });
        let mut end = self.ended();
        let mut opened = tokio::select! {
            result = receive => result.map_err(|_| Error::Closed)??,
            _ = end.changed() => return Err(Error::Closed),
        };
        let (stream, encoder, decoder) = opened.stream.take().expect("owned opened stream");
        let (sender, receiver) = make_channel(
            stream,
            encoder,
            decoder,
            kind,
            self.lifetime.clone(),
            &self.tasks,
        );
        if let Some(epoch) = windows_epoch {
            sender
                .send(message(Payload::WindowsSessionEpoch(
                    kd_proto::v1::WindowsSessionEpoch { epoch },
                )))
                .await?;
        }
        Ok((sender, receiver))
    }

    pub(super) fn set_windows_epoch(&self, epoch: u64) {
        self.windows_epoch.store(epoch, Ordering::Release);
    }

    /// Accepts the next known feature channel; unknown types are reset by the accept driver.
    pub async fn accept_channel(&self) -> Result<Channel> {
        if matches!(self.info.tofu, TofuResult::Changed { .. }) {
            return Err(Error::PermissionDenied);
        }
        let mut end = self.ended();
        if *end.borrow() != SessionEnd::Open {
            return Err(Error::Closed);
        }
        tokio::select! {
            channel = async { self.incoming.lock().await.recv().await } => channel.ok_or(Error::Closed),
            _ = end.changed() => Err(Error::Closed),
        }
    }

    /// Sends one encrypted, length-prefixed protobuf datagram using the current MTU.
    pub async fn send_datagram(&self, message: &SessionMessage) -> Result<()> {
        let mtu = self
            .lifetime
            .link
            .max_datagram_size()
            .unwrap_or(kd_transport::MAX_DATAGRAM_SIZE);
        let bytes = core::encode_datagram(
            &mut self
                .datagram_sender
                .lock()
                .expect("datagram sender poisoned"),
            message,
            mtu,
        )?;
        let length = bytes.len();
        self.lifetime.link.send_datagram(bytes.into()).await?;
        self.lifetime
            .traffic
            .0
            .sent
            .fetch_add(length as u64, Ordering::Relaxed);
        Ok(())
    }
    /// Receives a datagram; malformed/replayed datagrams are rejected without resetting keys.
    pub async fn recv_datagram(&self) -> Result<SessionMessage> {
        let _reading = self.datagram_read.lock().await;
        let bytes = self.lifetime.link.recv_datagram().await?;
        self.lifetime
            .traffic
            .0
            .received
            .fetch_add(bytes.len() as u64, Ordering::Relaxed);
        let mtu = self
            .lifetime
            .link
            .max_datagram_size()
            .unwrap_or(kd_transport::MAX_DATAGRAM_SIZE);
        let message = core::decode_datagram(
            &mut self
                .datagram_receiver
                .lock()
                .expect("datagram receiver poisoned"),
            &bytes,
            mtu,
        )?;
        self.lifetime.received();
        Ok(message)
    }

    /// Approves an observed TOFU change only after the application's explicit decision.
    pub fn confirm_peer_key(
        &mut self,
        approved: bool,
        known_peers: &mut impl KnownPeers,
    ) -> Result<()> {
        if let TofuResult::Changed { cached } = self.info.tofu {
            if !approved {
                return Err(Error::PeerKeyChanged {
                    cached,
                    presented: self.info.peer_identity,
                });
            }
            known_peers.put(&self.info.peer.id, self.info.peer_identity)?;
            self.info.tofu = TofuResult::Match;
        }
        Ok(())
    }

    /// Ends a viewer session locally when its physical link is already down.
    pub(super) fn close_if_reconnecting(&self, reason: CloseReason) -> bool {
        if reason == CloseReason::Unspecified
            || !self
                .lifetime
                .migration
                .as_ref()
                .is_some_and(|migration| migration.is_disconnected())
        {
            return false;
        }
        self.lifetime.end(SessionEnd::Closed(reason));
        self.lifetime.link.close("session closed during recovery");
        true
    }

    /// Exchanges encrypted Close/ack before closing the link. Timeout is an abnormal close.
    pub async fn close(&self, reason: CloseReason) -> Result<()> {
        let reason = super::health::compatible_close(
            reason,
            self.ready
                .as_ref()
                .is_some_and(|ready| ready.session_health),
        );
        self.exchange_close(reason).await
    }

    /// Closes the session on behalf of another controller of the same desktop.
    pub(super) async fn disconnect_by(&self, name: String) -> Result<()> {
        let _ = self.lifetime.disconnected_by.set(name);
        self.close(CloseReason::DisconnectedByHost).await
    }

    /// Exchanges the exact reason selected for the wire.
    pub(super) async fn exchange_close(&self, reason: CloseReason) -> Result<()> {
        if reason == CloseReason::Unspecified {
            return Err(Error::Protocol("invalid close reason"));
        }
        self.lifetime.local_close.send_if_modified(|closed| {
            let first = closed.is_none();
            closed.get_or_insert(reason);
            first
        });
        if let Some(migration) = &self.lifetime.migration {
            migration.disable_recovery();
        }
        let mut guard = self.cancellation_guard();
        let exchange = async {
            if !self.lifetime.close_sent.swap(true, Ordering::SeqCst) {
                let sent = self
                    .control
                    .send_wait(message(Payload::Close(Close {
                        reason: reason as i32,
                        disconnected_by: self.lifetime.disconnected_by.get().cloned(),
                    })))
                    .await;
                if self.lifetime.peer_close.borrow().is_none() {
                    sent?;
                }
            }
            while self.lifetime.peer_close.borrow().is_none() {
                let received = self.recv_control().await;
                if self.lifetime.peer_close.borrow().is_none() {
                    received?;
                }
            }
            Ok::<_, Error>(())
        };
        let result = tokio::time::timeout(CLOSE_TIMEOUT, Box::pin(exchange))
            .await
            .map_err(|_| Error::Timeout)
            .and_then(|result| result);
        if result.is_ok() {
            self.lifetime.end(SessionEnd::Closed(reason));
        } else {
            self.lifetime.fail("close acknowledgement missing");
        }
        self.lifetime.link.close("session closed");
        guard.disarm();
        result
    }

    /// Stops and joins all owned tasks. On remote Close, allows its acknowledgement to drain first.
    pub async fn shutdown(&self) {
        if self.lifetime.peer_close.borrow().is_some() {
            let _ = tokio::time::timeout(CLOSE_TIMEOUT, async {
                if let Some(migration) = &self.lifetime.migration {
                    // A replacement can retire the old link before the Close echo drains.
                    migration.wait_for_recovery().await;
                }
                self.physical_link_closed().await;
            })
            .await;
        }
        if self.end() == SessionEnd::Open {
            self.lifetime.fail(Error::Disconnected);
        }
        self.lifetime.link.close("session stopped");
        self.tasks.stop().await;
        if let Some(migration) = &self.lifetime.migration {
            migration.stop().await;
        }
    }

    /// Current grants, including subsequent revocations.
    pub fn permissions(&self) -> Vec<Permission> {
        self.grants.borrow().clone()
    }
    /// Watches complete grant replacements.
    pub fn permission_changes(&self) -> watch::Receiver<Vec<Permission>> {
        self.grants.subscribe()
    }
    /// Cumulative encrypted stream and datagram bytes sent and received after handshake.
    pub fn transferred_bytes(&self) -> u64 {
        self.lifetime.traffic.total_bytes()
    }
    /// Retains final byte accounting across cleanup and error exits.
    pub fn traffic(&self) -> SessionTraffic {
        self.lifetime.traffic.clone()
    }
    pub(crate) fn update_permissions(&self, #[allow(unused_mut)] mut permissions: Vec<Permission>) {
        #[cfg(feature = "screen")]
        permissions.retain(|grant| *grant != Permission::Camera);
        self.grants.send_modify(|previous| {
            #[cfg(feature = "audio")]
            if previous.contains(&Permission::Voice) && !permissions.contains(&Permission::Voice) {
                self.lifetime.voice_epoch.fetch_add(1, Ordering::Release);
            }
            #[cfg(feature = "screen")]
            if previous.contains(&Permission::Camera) {
                permissions.push(Permission::Camera);
            }
            *previous = permissions;
        });
    }
    #[cfg(feature = "screen")]
    pub(super) fn set_camera_grant(&self, granted: bool) {
        let changed = self.grants.send_if_modified(|grants| {
            let active = grants.contains(&Permission::Camera);
            if granted && !active {
                grants.push(Permission::Camera);
            } else if !granted && active {
                grants.retain(|grant| *grant != Permission::Camera);
            }
            granted != active
        });
        if changed {
            let _ = self
                .events
                .send(SessionEvent::Permissions(self.permissions()));
        }
    }
    #[cfg(feature = "audio")]
    pub(super) fn voice_epoch(&self) -> u64 {
        self.lifetime.voice_epoch.load(Ordering::Acquire)
    }
    /// Returns the original Noise and path-election role.
    pub fn transport_role(&self) -> Role {
        self.lifetime.role
    }

    pub(crate) fn publish_ready(&mut self, ready: SessionReady) {
        if ready.cast.is_some() {
            self.info.role = match self.info.role {
                Role::Controller => Role::Device,
                Role::Device => Role::Controller,
            };
            self.lifetime
                .media_host
                .store(self.info.role == Role::Device, Ordering::Relaxed);
        }
        if ready.second_screen_control {
            let (incoming, receive) = mpsc::channel(8);
            self.second_screen = Some((
                incoming,
                super::SecondScreenChannel {
                    send: self.control_sender(),
                    receive: Arc::new(tokio::sync::Mutex::new(receive)),
                    end: self.ended(),
                    grants: self.permission_changes(),
                },
            ));
        }
        if ready.negotiated.features.contains(&Feature::ControlSwitch) {
            let (incoming, receive) = mpsc::channel(8);
            self.switch = Some((
                incoming,
                SwitchChannel {
                    send: self.control_sender(),
                    receive: Arc::new(tokio::sync::Mutex::new(receive)),
                    end: self.ended(),
                },
            ));
        }
        if ready.negotiated.video_timing && ready.permissions.contains(&Permission::View) {
            let _ = self
                .lifetime
                .video_timing
                .set(SessionVideoTiming::new(self.info.role == Role::Controller));
        }
        self.lifetime.mark_active();
        self.update_permissions(ready.permissions.clone());
        let _ = self
            .events
            .send(SessionEvent::Negotiated(ready.negotiated.clone()));
        let _ = self
            .events
            .send(SessionEvent::Permissions(ready.permissions.clone()));
        self.ready = Some(ready);
    }
}

impl Drop for SecureSession {
    fn drop(&mut self) {
        self.lifetime.link.close("session dropped");
    }
}

async fn controller_noise(
    handshake: &mut SessionHandshake,
    writer: &mut BoxSendStream,
    reader: &mut BoxRecvStream,
    offer: &[u8],
    label: &[u8],
) -> Result<Vec<u8>> {
    write_handshake(writer, &handshake.write_message(offer)?).await?;
    let peer = handshake.read_message(&read_handshake(reader).await?)?;
    write_handshake(writer, &handshake.write_message(label)?).await?;
    Ok(peer)
}

async fn write_handshake(writer: &mut BoxSendStream, bytes: &[u8]) -> Result<()> {
    writer.write_u32(bytes.len() as u32).await?;
    writer.write_all(bytes).await?;
    writer.flush().await?;
    Ok(())
}

async fn read_handshake(reader: &mut BoxRecvStream) -> Result<Vec<u8>> {
    let length = reader.read_u32().await? as usize;
    if length == 0 || length > kd_crypto::MAX_HANDSHAKE_MESSAGE_LEN {
        return Err(Error::Protocol("invalid handshake length"));
    }
    let mut bytes = vec![0; length];
    reader.read_exact(&mut bytes).await?;
    Ok(bytes)
}

fn connection_critical(kind: ChannelKind) -> bool {
    matches!(
        kind,
        ChannelKind::Control | ChannelKind::Input | ChannelKind::Video | ChannelKind::Cursor
    )
}

async fn wait_replacement(status: &mut Option<(u64, watch::Receiver<MigrationStatus>)>) {
    match status {
        None => std::future::pending().await,
        Some((generation, status)) => loop {
            if status.borrow_and_update().generation != *generation {
                return;
            }
            if status.changed().await.is_err() {
                std::future::pending::<()>().await;
            }
        },
    }
}

async fn read_preamble(
    reader: &mut BoxRecvStream,
    bytes: &mut [u8; 12],
    lifetime: &Lifetime,
    video_generation: Option<u64>,
) -> Result<()> {
    let Some(migration) = &lifetime.migration else {
        tokio::time::timeout(Duration::from_secs(5), reader.read_exact(bytes))
            .await
            .map_err(|_| Error::Timeout)??;
        return Ok(());
    };
    let mut status = migration.status();
    let mut remaining = Duration::from_secs(5);
    let mut offset = 0;
    loop {
        let current = status.borrow_and_update().clone();
        if video_generation.is_some_and(|generation| generation != current.generation) {
            return Err(Error::ChannelReplaced);
        }
        let started = tokio::time::Instant::now();
        tokio::select! {
            count = reader.read(&mut bytes[offset..]) => {
                let count = count?;
                if count == 0 { return Err(Error::Disconnected); }
                offset += count;
                if offset == bytes.len() { return Ok(()); }
            }
            _ = tokio::time::sleep(remaining), if current.connected => return Err(Error::Timeout),
            changed = status.changed() => { changed.map_err(|_| Error::Closed)?; },
        }
        if current.connected {
            remaining = remaining.saturating_sub(started.elapsed());
        }
    }
}
