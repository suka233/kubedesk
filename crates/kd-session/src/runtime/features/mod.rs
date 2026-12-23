//! Permission-aware services over authenticated feature streams.

#[cfg(feature = "agent")]
mod agent;
pub(crate) mod annotation;
#[cfg(feature = "files")]
pub(in crate::runtime) mod app_files;
#[cfg(feature = "files")]
pub use app_files::AppViewRemoteFiles;
#[cfg(feature = "audio")]
mod audio;
#[cfg(feature = "audio")]
pub(super) use audio::SharedCastAudio;
#[cfg(feature = "screen")]
mod camera;
#[cfg(feature = "screen")]
pub use camera::{CameraHandle, CameraPhase, CameraPolicy, CameraState};
mod chat;
pub use chat::{GroupChat, GroupChatUpdate};
mod clipboard;
pub use clipboard::ClipboardState;
#[cfg(feature = "files")]
pub use clipboard::{
    NetworkReader as ClipboardFileReader, descriptors as clipboard_file_descriptors,
    pull_data as pull_clipboard_file, send_data as send_clipboard_file,
};
#[cfg(feature = "assist")]
pub(crate) mod elevation;
mod files;
mod resources;
#[cfg(feature = "assist")]
mod system;
mod terminal;
mod tunnel;
#[cfg(feature = "audio")]
mod voice;
#[cfg(feature = "audio")]
pub use voice::{VoiceEnd, VoiceHandle, VoicePhase, VoiceState};
#[cfg(feature = "audio")]
pub(super) use voice::{VoicePresence, VoiceRoom, join_local_voice};
#[cfg(feature = "workspace")]
pub(crate) mod workspace;
#[cfg(feature = "agent")]
pub use agent::{AgentCall, AgentCallOrigin, AgentReply};
#[cfg(feature = "audio")]
pub use kd_assist::audio::{AudioBackend, NativeAudio};
#[cfg(feature = "assist")]
pub use kd_assist::system::{NativeSystem, PowerAction, SystemBackend};
pub use resources::{
    ClipboardFactory, FeatureAvailability, FeatureLease, FileBackend, NativeTerminal,
    SpawnedTerminal, TerminalBackend, TerminalProcess,
};

pub use files::{FileTransfer, TransferJob, TransferState};
pub use kd_fs::{Direction, TaskId, TransferEvent, TransferProgress};
pub use terminal::{Terminal, TerminalEvent};
pub use tunnel::PortForward;

use super::windows_sessions::WindowsFeatures;
use super::{Channel, MessageReceiver, MessageSender, SecureSession, SessionEnd, message};
use crate::{Error, Result, Role, core::ChannelKind};
use kd_clipboard::{Clipboard, ClipboardContent, ClipboardSnapshot};
use kd_proto::v1::{self as wire, Permission, session_message::Payload};
use std::{
    future::Future,
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
};
use tokio::{
    sync::{OnceCell, broadcast, watch},
    task::JoinHandle,
};

/// Service resources and local restrictions. Clipboard access is opt-in.
pub struct FeatureOptions {
    /// Shared interactive whiteboard for hosted sessions.
    pub annotation: Option<annotation::AnnotationHost>,
    /// Optional login-user lifetime gate for feature channels.
    pub availability: Option<Arc<dyn FeatureAvailability>>,
    /// System audio backend; no device opens until explicitly enabled.
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn AudioBackend>,
    /// Independent full-duplex voice backend. None disables native voice in this role.
    #[cfg(feature = "audio")]
    pub voice: Option<Arc<dyn kd_assist::voice::VoiceBackend>>,
    /// Camera in the hosting process. A login worker takes precedence when configured.
    #[cfg(feature = "screen")]
    pub camera: Option<Arc<dyn kd_capture::camera::CameraBackend>>,
    /// Live camera limits for one authenticated host session.
    #[cfg(feature = "screen")]
    pub camera_policy: Option<watch::Receiver<CameraPolicy>>,
    /// Shared input gate across host sessions while a local camera prompt is open.
    #[cfg(feature = "screen")]
    pub camera_prompts: Arc<std::sync::atomic::AtomicUsize>,
    /// Interactive power/privacy backend. Services may supply an interactive proxy.
    #[cfg(feature = "assist")]
    pub system: Arc<dyn SystemBackend>,
    /// Optional Windows portable host or temporary service integration.
    #[cfg(feature = "assist")]
    pub elevation: Option<elevation::HostElevation>,
    /// Bounded host-owned dispatcher for Agent operations. None denies requests.
    #[cfg(feature = "agent")]
    pub agent: Option<tokio::sync::mpsc::Sender<AgentCall>>,
    /// Injected clipboard, including deterministic test implementations.
    pub clipboard: Option<Arc<dyn Clipboard>>,
    /// Opens a clipboard pinned to the authenticated service desktop.
    pub clipboard_factory: Option<ClipboardFactory>,
    /// Opens the native clipboard on first use when no adapter was supplied.
    pub native_clipboard: bool,
    /// Exchanges text and PNGs with the application when no adapter was supplied.
    pub app_clipboard: bool,
    /// Per-host local workspace zoom memory for controller sessions.
    #[cfg(feature = "workspace")]
    pub workspace_zoom: Option<Arc<dyn workspace::WorkspaceZoomPreferences>>,
    /// Optional clipboard pinned to the workspace's user desktop.
    #[cfg(feature = "workspace")]
    pub workspace_screenshot: Option<Arc<dyn workspace::WorkspaceScreenshotBackend>>,
    /// Filesystem root for the host's file service; None exposes virtual roots.
    pub file_root: Option<PathBuf>,
    /// Restricts tunnel destinations to resolved loopback addresses.
    pub tunnel_localhost_only: bool,
    /// Replies to incoming chat messages, useful for connection diagnostics.
    pub echo_chat: bool,
}
impl Default for FeatureOptions {
    fn default() -> Self {
        Self {
            annotation: None,
            availability: None,
            #[cfg(feature = "audio")]
            audio: Arc::new(NativeAudio),
            #[cfg(feature = "audio")]
            voice: cfg!(any(windows, target_os = "macos"))
                .then(|| Arc::new(kd_assist::voice::NativeVoice) as Arc<_>),
            #[cfg(feature = "screen")]
            camera: None,
            #[cfg(feature = "screen")]
            camera_policy: None,
            #[cfg(feature = "screen")]
            camera_prompts: Arc::default(),
            #[cfg(feature = "assist")]
            system: Arc::new(NativeSystem),
            #[cfg(feature = "assist")]
            elevation: None,
            #[cfg(feature = "agent")]
            agent: None,
            clipboard: None,
            clipboard_factory: None,
            native_clipboard: false,
            app_clipboard: false,
            #[cfg(feature = "workspace")]
            workspace_zoom: None,
            #[cfg(feature = "workspace")]
            workspace_screenshot: None,
            file_root: None,
            tunnel_localhost_only: true,
            echo_chat: false,
        }
    }
}

/// Application events from feature channels.
#[derive(Clone, Debug)]
pub enum FeatureEvent {
    /// A decoded audio frame was delivered to the playback sink.
    #[cfg(feature = "audio")]
    Audio { sequence: u64 },
    /// A UTF-8 message received from the peer.
    Chat(String),
    /// A clipboard representation was applied or offered.
    Clipboard {
        format: wire::ClipboardFormat,
        received: bool,
        /// A single-line preview for text events on the controller.
        preview: Option<String>,
        /// Text or a PNG delivered to the app-managed clipboard.
        content: Option<Arc<ClipboardContent>>,
        /// The app-managed clipboard skipped a files offer.
        unsupported: bool,
    },
    /// A feature operation failed without ending the desktop session.
    Error(String),
}

struct Tasks {
    runtime: tokio::runtime::Handle,
    handles: Mutex<Vec<JoinHandle<()>>>,
    stopped: AtomicBool,
}
impl Tasks {
    fn spawn(
        &self,
        session: Arc<SecureSession>,
        future: impl Future<Output = Result<()>> + Send + 'static,
    ) -> Result<()> {
        let mut handles = self.handles.lock().expect("feature tasks poisoned");
        handles.retain(|task| !task.is_finished());
        if self.stopped.load(Ordering::SeqCst) {
            return Err(Error::Closed);
        }
        if handles.len() >= 64 {
            return Err(Error::QueueFull);
        }
        handles.push(self.runtime.spawn(async move {
            let mut end = session.ended();
            if *end.borrow() != SessionEnd::Open {
                return;
            }
            tokio::select! { _ = end.changed() => {}, result = future => {
                if let Err(error) = result { tracing::debug!(%error, "feature stream stopped"); }
            }}
        }));
        Ok(())
    }
    async fn stop(&self) {
        self.stopped.store(true, Ordering::SeqCst);
        let handles = std::mem::take(&mut *self.handles.lock().expect("feature tasks poisoned"));
        for task in &handles {
            task.abort();
        }
        for task in handles {
            let _ = task.await;
        }
    }
}
impl Drop for Tasks {
    fn drop(&mut self) {
        for task in self
            .handles
            .get_mut()
            .expect("feature tasks poisoned")
            .drain(..)
        {
            task.abort();
        }
    }
}

struct Context {
    #[cfg(feature = "audio")]
    cast_audio: std::sync::OnceLock<Arc<SharedCastAudio>>,
    annotation: Option<annotation::Controller>,
    annotation_host: Option<annotation::HostSession>,
    annotation_draw: bool,
    #[cfg(all(feature = "audio", feature = "recording"))]
    recording: super::recording::RecordingControl,
    #[cfg(feature = "audio")]
    audio_sender: Mutex<Option<MessageSender>>,
    #[cfg(feature = "audio")]
    audio_control: tokio::sync::Mutex<()>,
    #[cfg(feature = "audio")]
    audio_enabled: watch::Sender<bool>,
    #[cfg(feature = "audio")]
    audio_volume: std::sync::atomic::AtomicU32,
    #[cfg(feature = "audio")]
    audio_serving: AtomicBool,
    #[cfg(feature = "audio")]
    voice: voice::VoiceControl,
    #[cfg(feature = "screen")]
    camera: camera::CameraControl,
    #[cfg(feature = "assist")]
    privacy: Mutex<Option<Box<dyn kd_assist::system::PrivacyGuard>>>,
    session: Arc<SecureSession>,
    collaboration: Option<super::collaboration::Peer>,
    options: FeatureOptions,
    windows: Option<watch::Receiver<Option<Arc<WindowsFeatures>>>>,
    tasks: Tasks,
    events: broadcast::Sender<FeatureEvent>,
    chat: OnceCell<MessageSender>,
    group_chat: Option<GroupChat>,
    host_chat: Mutex<Option<chat::Feed>>,
    clipboard: OnceCell<Arc<dyn Clipboard>>,
    clip_sender: tokio::sync::Mutex<Option<MessageSender>>,
    clip_active: AtomicBool,
    clip_state: watch::Sender<ClipboardState>,
    clip_refresh: tokio::sync::Notify,
    offer: Mutex<Option<(u64, Arc<ClipboardSnapshot>, u64)>>,
    app_offer: Mutex<Option<clipboard::AppOffer>>,
    next_offer: AtomicU64,
    #[cfg(feature = "files")]
    app_files: app_files::AppFiles,
    #[cfg(feature = "workspace")]
    workspace_dispatch: OnceCell<tokio::sync::mpsc::Sender<super::host::HostCommand>>,
    #[cfg(feature = "workspace")]
    workspace_target: watch::Sender<Option<wire::WorkspaceTarget>>,
    #[cfg(feature = "workspace")]
    workspace_requests: Arc<tokio::sync::Mutex<()>>,
    #[cfg(feature = "workspace")]
    workspace_screenshot: tokio::sync::Mutex<()>,
}

async fn retired(available: &mut Option<watch::Receiver<bool>>) {
    match available {
        Some(available) => {
            let _ = available.wait_for(|value| !*value).await;
        }
        None => std::future::pending().await,
    }
}
impl Context {
    async fn legacy_chat_sender(self: &Arc<Self>) -> Result<&MessageSender> {
        self.chat
            .get_or_try_init(|| async {
                let (sender, receiver) = self.session.open_channel(ChannelKind::Chat).await?;
                let context = self.clone();
                let reply = sender.clone();
                self.spawn(async move { chat::receive_legacy(context, reply, receiver).await })?;
                Ok(sender)
            })
            .await
    }

    fn input_suspended(&self) -> bool {
        #[cfg(feature = "screen")]
        if self.options.camera_prompts.load(Ordering::Acquire) != 0 {
            return true;
        }
        #[cfg(feature = "assist")]
        if let Some(elevation::HostElevation::Portable(host)) = &self.options.elevation {
            return host.pending();
        }
        false
    }

    fn require(&self, permission: Permission) -> Result<()> {
        if self.session.end() != SessionEnd::Open {
            return Err(Error::Closed);
        }
        if !self.session.permissions().contains(&permission) {
            return Err(Error::PermissionDenied);
        }
        Ok(())
    }
    fn negotiated(&self, kind: ChannelKind) -> Result<()> {
        if !self
            .session
            .ready()
            .expect("authenticated features")
            .negotiated
            .channels
            .iter()
            .any(|v| *v as u32 == kind as u32)
        {
            return Err(Error::PermissionDenied);
        }
        Ok(())
    }
    fn spawn(&self, future: impl Future<Output = Result<()>> + Send + 'static) -> Result<()> {
        // Box the service before composing the error and session-end handlers.
        let future = Box::pin(future);
        let events = self.events.clone();
        let session = self.session.clone();
        self.tasks.spawn(self.session.clone(), async move {
            let result = future.await;
            if let Err(error) = &result
                && session.end() == SessionEnd::Open
                && !session.is_closing()
            {
                let _ = events.send(FeatureEvent::Error(error.to_string()));
            }
            result
        })
    }
    async fn denied(&self, permission: Permission) {
        let mut grants = self.session.permission_changes();
        loop {
            if !grants.borrow_and_update().contains(&permission) {
                return;
            }
            if grants.changed().await.is_err() {
                return;
            }
        }
    }
    fn clip_out(&self) -> Permission {
        if self.session.info().role == Role::Device {
            Permission::ClipboardRead
        } else {
            Permission::ClipboardWrite
        }
    }
    fn clip_in(&self) -> Permission {
        if self.session.info().role == Role::Device {
            Permission::ClipboardWrite
        } else {
            Permission::ClipboardRead
        }
    }
}

/// Cloneable feature APIs. Every operation checks the latest authorization.
#[derive(Clone)]
pub struct FeatureHandle {
    context: Arc<Context>,
    pub(super) match_window: Option<super::viewer::MatchWindowControl>,
    pub(super) app_view: Option<super::viewer::AppViewControl>,
}
impl FeatureHandle {
    /// Reports the local presentation tier of an application window.
    pub async fn report_app_view_window_presence(
        &self,
        window_id: u64,
        stream_id: u64,
        presence: wire::AppViewWindowPresence,
    ) -> Result<()> {
        self.app_view
            .as_ref()
            .ok_or(Error::AppView(wire::AppViewStatus::Unsupported))?
            .report_window_presence(
                &self.context.session,
                window_id,
                stream_id,
                presence != wire::AppViewWindowPresence::Hidden,
                presence,
            )
            .await
    }

    /// Subscribes or unsubscribes specific windows in one application view.
    pub async fn set_app_view_windows_subscribed(
        &self,
        update: wire::AppViewWindowSubscription,
    ) -> Result<()> {
        self.app_view
            .as_ref()
            .ok_or(Error::AppView(wire::AppViewStatus::Unsupported))?
            .set_window_subscription(update)
            .await
    }

    /// Requests a fresh keyframe for the addressed application window stream.
    pub async fn request_app_view_keyframe(&self, stream_id: u64) -> Result<()> {
        if !self.permissions().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        self.context
            .session
            .control_sender()
            .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                display_id: stream_id,
            })))
            .await
    }

    /// Returns the latest decoded frame rate sample for each application window.
    pub fn app_view_display_fps(&self) -> std::collections::BTreeMap<u64, f64> {
        self.app_view
            .as_ref()
            .map_or_else(Default::default, |view| view.display_fps())
    }

    /// Takes over the host's remote application slot using a local catalog ID.
    pub async fn take_over_app_view(
        &self,
        app_id: u64,
        size: super::MatchWindowSize,
    ) -> Result<super::AppViewDisplay> {
        self.app_view
            .as_ref()
            .ok_or(Error::AppView(wire::AppViewStatus::Unsupported))?
            .take_over(app_id, size)
            .await
    }

    /// Takes over the slot and requests separate application window streams.
    pub async fn take_over_app_view_windows(
        &self,
        app_id: u64,
        size: super::MatchWindowSize,
    ) -> Result<super::AppViewDisplay> {
        self.app_view
            .as_ref()
            .ok_or(Error::AppView(wire::AppViewStatus::Unsupported))?
            .take_over_windows(app_id, size)
            .await
    }

    /// Takes over the application slot with the requested window selection.
    pub async fn take_over_app_view_selected(
        &self,
        app_id: u64,
        size: super::MatchWindowSize,
        seamless: bool,
        selection: Option<wire::AppViewWindowSelection>,
    ) -> Result<super::AppViewDisplay> {
        self.app_view
            .as_ref()
            .ok_or(Error::AppView(wire::AppViewStatus::Unsupported))?
            .open(
                wire::AppViewAction::TakeOver,
                app_id,
                size,
                seamless,
                selection,
                true,
            )
            .await
    }

    /// Starts a window match or takes it over if the host grants this viewer control.
    pub async fn take_over_match_window(
        &self,
        size: wire::MatchWindowSize,
    ) -> Result<super::MatchedDisplay> {
        self.match_window
            .as_ref()
            .ok_or(Error::VirtualDisplay(
                wire::VirtualDisplayStatus::Unsupported,
            ))?
            .take_over(size)
            .await
    }

    /// Checks a host-wide operation and returns the number of other affected controllers.
    pub fn shared_action_allowed(&self) -> Result<u32> {
        self.context
            .collaboration
            .as_ref()
            .map_or(Ok(0), |peer| peer.shared_action())
    }

    /// Publishes a successful host-wide action to the other controllers.
    pub fn announce_shared_action(&self, action: wire::SharedAction) {
        if let Some(peer) = &self.context.collaboration {
            peer.announce(action);
        }
    }

    /// Controller-side whiteboard, when both peers negotiated it.
    pub fn annotation(&self) -> Option<annotation::AnnotationSender> {
        self.context
            .annotation
            .as_ref()
            .filter(|value| value.draw)
            .map(|value| value.sender.clone())
    }

    /// Reads the shared whiteboard without requiring the draw permission.
    pub fn annotation_reader(&self) -> Option<annotation::AnnotationReader> {
        self.context.annotation.as_ref()?.reader.clone()
    }

    /// Capture policy and availability for a drawing or read-only controller.
    pub fn annotation_status(&self) -> Option<watch::Receiver<annotation::AnnotationStatus>> {
        Some(self.context.annotation.as_ref()?.sender.status())
    }

    /// Clears the local participant's ink.
    pub async fn clear_my_annotations(&self) -> Result<()> {
        self.context
            .annotation
            .as_ref()
            .ok_or(Error::Unsupported("annotations"))?
            .sender
            .clear_mine()
            .await
    }

    /// Clears the full shared whiteboard when this participant holds control.
    pub async fn clear_annotations(&self) -> Result<()> {
        self.context
            .annotation
            .as_ref()
            .ok_or(Error::Unsupported("annotations"))?
            .sender
            .clear()
            .await
    }

    /// Watches whiteboard state for this incoming session.
    pub fn host_annotation(&self) -> Option<watch::Receiver<annotation::AnnotationStatus>> {
        self.context
            .annotation_host
            .as_ref()
            .map(|value| value.state())
    }

    /// Camera controls when this authenticated session negotiated the feature.
    #[cfg(feature = "screen")]
    pub fn camera(&self) -> Option<CameraHandle> {
        CameraHandle::new(&self.context)
    }

    /// Two-way voice controls when the peer and local endpoint support the channel.
    #[cfg(feature = "audio")]
    pub fn voice(&self) -> Option<VoiceHandle> {
        VoiceHandle::new(&self.context)
    }

    /// Window workspace negotiated with this host, if supported.
    #[cfg(feature = "workspace")]
    pub fn workspace(&self) -> Option<workspace::Workspace> {
        workspace::Workspace::new(self.context.clone())
    }
    /// Current authorization, including live policy updates.
    pub fn permissions(&self) -> Vec<Permission> {
        self.context.session.permissions()
    }
    /// Watches the complete current grants, including policy revocation.
    pub fn permission_changes(&self) -> watch::Receiver<Vec<Permission>> {
        self.context.session.permission_changes()
    }
    /// Starts/stops authorized system audio playback.
    #[cfg(feature = "audio")]
    pub async fn set_audio_enabled(&self, enabled: bool) -> Result<()> {
        audio::enable(self.context.clone(), enabled, true).await
    }
    /// Receives authorized audio into the active recording without opening local playback.
    #[cfg(all(feature = "audio", feature = "recording"))]
    pub async fn enable_recording_audio(&self) -> Result<()> {
        if !self.context.recording.active() {
            return Err(Error::Protocol("recording is not active"));
        }
        audio::enable(self.context.clone(), true, false).await
    }
    /// Sets local playback gain in the inclusive range 0 through 1.
    #[cfg(feature = "audio")]
    pub fn set_audio_volume(&self, volume: f32) -> Result<()> {
        if !volume.is_finite() || !(0.0..=1.0).contains(&volume) {
            return Err(Error::Protocol("invalid audio volume"));
        }
        self.context
            .audio_volume
            .store(volume.to_bits(), Ordering::Relaxed);
        Ok(())
    }
    /// Requests one host-authorized session/power operation.
    #[cfg(feature = "assist")]
    pub async fn power(&self, action: PowerAction) -> Result<()> {
        system::power(self.context.clone(), action, None).await
    }
    /// Prepares a power confirmation with the current count of other disconnected viewers.
    #[cfg(feature = "assist")]
    pub async fn power_impact(&self, action: PowerAction) -> Result<u32> {
        system::power_impact(self.context.clone(), action).await
    }

    /// Executes a confirmed power action only if the disconnect count still matches.
    #[cfg(feature = "assist")]
    pub async fn confirmed_power(
        &self,
        action: PowerAction,
        expected_disconnects: u32,
    ) -> Result<()> {
        system::power(self.context.clone(), action, Some(expected_disconnects)).await
    }

    /// The remote Windows host's administrator mode, when negotiated.
    #[cfg(feature = "assist")]
    pub fn elevation_mode(&self) -> wire::ElevationMode {
        elevation::mode(&self.context)
    }
    /// Asks the host for local consent; progress is delivered before the final result.
    #[cfg(feature = "assist")]
    pub async fn request_elevation(
        &self,
        progress: impl FnMut(elevation::ElevationProgress),
    ) -> Result<elevation::ElevationProgress> {
        elevation::request(self.context.clone(), progress).await
    }
    /// Enables/disables the local capture-excluded overlay on the host.
    #[cfg(feature = "assist")]
    pub async fn set_privacy(&self, enabled: bool, block_input: bool) -> Result<()> {
        system::privacy(self.context.clone(), enabled, block_input).await
    }
    /// Reads host-reported hardware addresses inside the authenticated session.
    #[cfg(feature = "assist")]
    pub async fn remote_macs(&self) -> Result<Vec<[u8; 6]>> {
        system::macs(self.context.clone()).await
    }
    /// Executes one structured agent request on its own encrypted stream.
    #[cfg(feature = "agent")]
    pub async fn agent_call(&self, method: &str, params: serde_json::Value) -> Result<AgentReply> {
        agent::call(self.context.clone(), method, params).await
    }
    /// Subscribes to chat, clipboard and service diagnostics.
    pub fn subscribe(&self) -> broadcast::Receiver<FeatureEvent> {
        self.context.events.subscribe()
    }
    /// Sends a chat message, opening its encrypted stream on demand.
    pub async fn send_chat(&self, text: impl Into<String>) -> Result<()> {
        let ctx = &self.context;
        ctx.require(Permission::Chat)?;
        ctx.negotiated(ChannelKind::Chat)?;
        let text = text.into();
        if let Some(chat) = &ctx.group_chat {
            return chat.send(text).await;
        }
        super::collaboration::chat::validate_text(&text)?;
        let sender = ctx.legacy_chat_sender().await?;
        ctx.require(Permission::Chat)?;
        sender
            .send_wait(message(Payload::ChatMessage(wire::ChatMessage { text })))
            .await
    }

    /// Group chat access when the controller and host negotiated it.
    pub fn group_chat(&self) -> Option<GroupChat> {
        self.context.group_chat.clone()
    }
    /// Creates a resumable transfer queue rooted at an existing local directory.
    pub async fn files(&self, local_root: impl Into<PathBuf>) -> Result<FileTransfer> {
        files::connect(self.context.clone(), local_root.into()).await
    }
    /// Enables or disables clipboard synchronization in both directions.
    pub async fn set_clipboard_enabled(&self, enabled: bool) -> Result<()> {
        clipboard::enable(self.context.clone(), enabled).await
    }
    /// Current local clipboard synchronization switch.
    pub fn clipboard_enabled(&self) -> bool {
        self.context.clip_state.borrow().enabled
    }
    /// Watches the local sync switch, including channel closure and grant loss.
    pub fn clipboard_state(&self) -> watch::Receiver<ClipboardState> {
        self.context.clip_state.subscribe()
    }
    /// Whether this session exchanges clipboard items with the application.
    pub fn clipboard_app_managed(&self) -> bool {
        clipboard::app_managed(&self.context)
    }
    /// Sends text or PNG bytes from the app after the peer requests the offer.
    pub async fn send_clipboard(&self, content: ClipboardContent) -> Result<()> {
        clipboard::send(&self.context, content).await
    }
    /// Offers the current native clipboard item from another connection, if allowed.
    pub fn sync_clipboard_from_peer(&self) -> Result<()> {
        clipboard::sync_from_other_peer(&self.context)
    }
    /// Opens an interactive PTY with an optional shell executable.
    pub async fn open_terminal(&self, shell: &str, rows: u32, columns: u32) -> Result<Terminal> {
        terminal::open(self.context.clone(), shell, rows, columns).await
    }
    /// Has the host dial a destination once, without a local listener. `Unavailable` means
    /// that the host has no login it could forward ports for.
    pub async fn probe_port(
        &self,
        remote_host: impl Into<String>,
        remote_port: u16,
    ) -> Result<wire::TunnelStatus> {
        tunnel::probe(self.context.clone(), remote_host.into(), remote_port).await
    }
    /// Listens on IPv4 loopback and opens one encrypted stream per incoming TCP connection.
    pub async fn open_port_forward(
        &self,
        local_port: u16,
        remote_host: impl Into<String>,
        remote_port: u16,
    ) -> Result<PortForward> {
        tunnel::listen(
            self.context.clone(),
            local_port,
            remote_host.into(),
            remote_port,
        )
        .await
    }
}

/// Service dispatcher owned by a host or viewer driver.
pub(crate) struct Features {
    context: Arc<Context>,
}
impl Features {
    #[cfg(feature = "audio")]
    pub(super) fn set_cast_audio(&self, audio: Arc<SharedCastAudio>) {
        let _ = self.context.cast_audio.set(audio);
    }

    #[cfg(feature = "files")]
    pub(super) fn app_files(&self) -> FeatureHandle {
        FeatureHandle {
            context: self.context.clone(),
            match_window: None,
            app_view: None,
        }
    }

    pub(crate) fn input_suspended(&self) -> bool {
        self.context.input_suspended()
    }

    pub(super) async fn macos_screen_locked(&self) -> Option<bool> {
        #[cfg(feature = "assist")]
        {
            let system = self.context.options.system.clone();
            tokio::task::spawn_blocking(move || {
                kd_capture::with_platform_context(|| system.macos_screen_locked())
            })
            .await
            .ok()
            .flatten()
        }
        #[cfg(not(feature = "assist"))]
        None
    }

    pub(super) fn macos_screen_lock_changes(&self) -> Option<watch::Receiver<()>> {
        #[cfg(feature = "assist")]
        return self.context.options.system.macos_screen_lock_changes();
        #[cfg(not(feature = "assist"))]
        None
    }

    pub(super) fn portable_elevation(&self) -> bool {
        #[cfg(feature = "assist")]
        return matches!(
            self.context.options.elevation,
            Some(elevation::HostElevation::Portable(_))
        );
        #[cfg(not(feature = "assist"))]
        false
    }

    pub(super) fn elevation_preparing(&self) -> bool {
        #[cfg(feature = "assist")]
        return matches!(&self.context.options.elevation, Some(elevation::HostElevation::Portable(host)) if host.preparing());
        #[cfg(not(feature = "assist"))]
        false
    }

    pub(crate) fn new(
        session: Arc<SecureSession>,
        options: FeatureOptions,
        collaboration: Option<super::collaboration::Peer>,
        windows: Option<watch::Receiver<Option<Arc<WindowsFeatures>>>>,
        #[cfg(all(feature = "audio", feature = "recording"))]
        recording: super::recording::RecordingControl,
    ) -> (Self, FeatureHandle) {
        let ready = session.ready().expect("authenticated features");
        let annotation_draw = crate::core::annotation_negotiated(&ready.negotiated);
        let shared_ink = annotation::shared(&ready.negotiated);
        let controller = session.info().role == Role::Controller;
        let group_negotiated = chat::negotiated(&ready.negotiated);
        let (group_chat, chat_client) = if group_negotiated && controller {
            let (chat, client) = chat::Client::new(&session);
            (Some(chat), Some(client))
        } else {
            (None, None)
        };
        let host_chat = collaboration
            .as_ref()
            .filter(|_| ready.negotiated.channels.contains(&wire::ChannelKind::Chat))
            .map(chat::Feed::new);
        let annotation_host = options
            .annotation
            .as_ref()
            .filter(|_| (annotation_draw || shared_ink) && !controller)
            .map(|host| {
                host.join(
                    annotation_draw && ready.permissions.contains(&Permission::Annotation),
                    windows.is_some(),
                    ready.permissions.contains(&Permission::View),
                    shared_ink,
                    collaboration.clone(),
                )
            });
        let context = Arc::new(Context {
            #[cfg(feature = "audio")]
            cast_audio: std::sync::OnceLock::new(),
            annotation: ((annotation_draw || shared_ink) && controller)
                .then(|| annotation::Controller::new(annotation_draw, shared_ink)),
            annotation_host,
            annotation_draw,
            #[cfg(all(feature = "audio", feature = "recording"))]
            recording,
            #[cfg(feature = "audio")]
            audio_sender: Mutex::new(None),
            #[cfg(feature = "audio")]
            audio_control: tokio::sync::Mutex::new(()),
            #[cfg(feature = "audio")]
            audio_enabled: watch::channel(false).0,
            #[cfg(feature = "audio")]
            audio_volume: std::sync::atomic::AtomicU32::new(1.0f32.to_bits()),
            #[cfg(feature = "audio")]
            audio_serving: AtomicBool::new(false),
            #[cfg(feature = "audio")]
            voice: voice::VoiceControl::default(),
            #[cfg(feature = "screen")]
            camera: camera::CameraControl::default(),
            #[cfg(feature = "assist")]
            privacy: Mutex::new(None),
            session,
            collaboration,
            options,
            windows,
            tasks: Tasks {
                runtime: tokio::runtime::Handle::current(),
                handles: Mutex::new(Vec::new()),
                stopped: AtomicBool::new(false),
            },
            events: broadcast::channel(128).0,
            chat: OnceCell::new(),
            group_chat,
            host_chat: Mutex::new(host_chat),
            clipboard: OnceCell::new(),
            clip_sender: tokio::sync::Mutex::new(None),
            clip_active: AtomicBool::new(false),
            clip_state: watch::channel(ClipboardState::default()).0,
            clip_refresh: tokio::sync::Notify::new(),
            offer: Mutex::new(None),
            app_offer: Mutex::new(None),
            next_offer: AtomicU64::new(1),
            #[cfg(feature = "files")]
            app_files: app_files::AppFiles::default(),
            #[cfg(feature = "workspace")]
            workspace_dispatch: OnceCell::new(),
            #[cfg(feature = "workspace")]
            workspace_target: watch::channel(None).0,
            #[cfg(feature = "workspace")]
            workspace_requests: Arc::new(tokio::sync::Mutex::new(())),
            #[cfg(feature = "workspace")]
            workspace_screenshot: tokio::sync::Mutex::new(()),
        });
        #[cfg(any(feature = "audio", feature = "assist"))]
        {
            let weak = Arc::downgrade(&context);
            let mut grants = context.session.permission_changes();
            let _ = context.spawn(async move {
                loop {
                    if grants.changed().await.is_err() {
                        return Ok(());
                    }
                    let Some(ctx) = weak.upgrade() else {
                        return Ok(());
                    };
                    let updated = grants.borrow_and_update().clone();
                    #[cfg(feature = "assist")]
                    if !updated.contains(&Permission::Privacy) {
                        ctx.privacy.lock().expect("privacy poisoned").take();
                    }
                    #[cfg(feature = "audio")]
                    if !updated.contains(&Permission::Audio) {
                        ctx.audio_enabled.send_replace(false);
                    }
                }
            });
        }
        if context.annotation.is_some() {
            let ctx = context.clone();
            let _ = context.spawn(async move {
                ctx.annotation
                    .as_ref()
                    .expect("negotiated controller annotation")
                    .run(ctx.session.clone())
                    .await
            });
        }
        if let Some(client) = chat_client {
            let ctx = context.clone();
            let _ = context.spawn(async move { client.run(&ctx.session, &ctx.events).await });
        }
        if !group_negotiated
            && let Some(peer) = &context.collaboration
            && let Some(feed) = context.host_chat.lock().expect("host chat poisoned").take()
        {
            let ctx = context.clone();
            let own_id = peer.id();
            let _ = context.spawn(async move { feed.deliver_legacy(ctx, own_id).await });
        }
        (
            Self {
                context: context.clone(),
            },
            FeatureHandle {
                context,
                match_window: None,
                app_view: None,
            },
        )
    }
    #[cfg(feature = "workspace")]
    pub(crate) fn workspace_host(
        &self,
        sender: tokio::sync::mpsc::Sender<super::host::HostCommand>,
    ) {
        let _ = self.context.workspace_dispatch.set(sender);
    }

    #[cfg(feature = "workspace")]
    pub(crate) fn workspace_target(&self, target: Option<wire::WorkspaceTarget>) {
        self.context.workspace_target.send_replace(target);
    }

    pub(crate) fn annotation_displays(&self, displays: &super::DisplayMap) {
        if let Some(host) = &self.context.annotation_host {
            host.displays(displays);
        }
    }

    pub(crate) fn annotation_permission(&self, grants: &[Permission]) {
        if let Some(host) = &self.context.annotation_host {
            host.set_permissions(
                self.context.annotation_draw && grants.contains(&Permission::Annotation),
                grants.contains(&Permission::View),
            );
        }
    }

    pub(crate) fn attach_annotation_desktop(
        &self,
        login: u64,
        overlay: Arc<dyn kd_assist::annotation::Overlay>,
        displays: &super::DisplayMap,
    ) {
        if let Some(host) = &self.context.annotation_host {
            host.attach_desktop(login, overlay, displays);
        }
    }

    pub(crate) fn detach_annotation_desktop(&self) {
        if let Some(host) = &self.context.annotation_host {
            host.detach_desktop();
        }
    }

    pub(crate) fn annotation_ended(&self) {
        if let Some(host) = &self.context.annotation_host {
            host.leave();
        }
    }

    pub(crate) fn accept(&self, (kind, sender, receiver): Channel) -> Result<()> {
        let ctx = self.context.clone();
        ctx.negotiated(kind)?;
        // The whiteboard stream survives desktop changes. Each update is checked
        // against the revision of the currently attached desktop.
        if kind == ChannelKind::Annotation {
            return self.context.spawn(async move {
                let host = ctx
                    .annotation_host
                    .as_ref()
                    .ok_or(Error::PermissionDenied)?;
                host.serve(sender, receiver).await
            });
        }
        if kind == ChannelKind::Chat
            && ctx.session.info().role == Role::Device
            && chat::negotiated(
                &ctx.session
                    .ready()
                    .expect("authenticated features")
                    .negotiated,
            )
        {
            let feed = ctx
                .host_chat
                .lock()
                .expect("host chat poisoned")
                .take()
                .ok_or(Error::Protocol("duplicate group chat channel"))?;
            return self.context.spawn(feed.serve(ctx, sender, receiver));
        }
        let resource = matches!(
            kind,
            ChannelKind::File
                | ChannelKind::Clipboard
                | ChannelKind::Terminal
                | ChannelKind::Tunnel
        );
        let desktop = ctx
            .windows
            .as_ref()
            .and_then(|bound| bound.borrow().clone());
        let mut desktop_available = desktop
            .as_ref()
            .map(|desktop| desktop.available.subscribe());
        let ready = ctx.session.ready().expect("authenticated features");
        let device = ctx.session.info().role == Role::Device;
        // The controller names the login it means on every such channel, even
        // where this session is not tied to one.
        let names_login = device
            && crate::core::windows_session_bound_channel(kind)
            && ready
                .negotiated
                .features
                .contains(&wire::Feature::WindowsSessions);
        let availability = if resource && device && !ready.tunnel_only() {
            if ctx.windows.is_some() {
                desktop.as_ref().map(|desktop| desktop.user.clone())
            } else {
                ctx.options.availability.clone()
            }
        } else {
            None
        };
        self.context.spawn(async move {
            let mut receiver = receiver;
            let eligible = if names_login {
                let request = tokio::time::timeout(std::time::Duration::from_secs(5), receiver.recv())
                    .await.map_err(|_| Error::Timeout)??;
                match request.payload {
                    Some(Payload::WindowsSessionEpoch(epoch)) => desktop.as_ref().is_some_and(|desktop| desktop.epoch == epoch.epoch),
                    _ => return Err(Error::Protocol("expected Windows session epoch")),
                }
            } else {
                desktop.is_some()
            };
            let waiting_for_desktop = ctx.windows.is_some() && !eligible;
            if resource {
                if waiting_for_desktop {
                    return unavailable(&sender, &mut receiver).await;
                }
                let result = {
                    let service = async {
                        let lease = match availability {
                            Some(factory) => Some(factory.acquire().await?),
                            None => None,
                        };
                        let mut available = lease.as_ref().map(|lease| lease.available.clone());
                        tokio::select! {
                            biased;
                            _ = retired(&mut available) => Err(Error::Unavailable),
                            result = Box::pin(serve_resource(ctx, sender.clone(), &mut receiver, kind, lease)) => result,
                        }
                    };
                    tokio::select! {
                        biased;
                        _ = retired(&mut desktop_available) => Err(Error::Unavailable),
                        result = service => result,
                    }
                    // Drop native resources before reusing the receive half for shutdown.
                }
                .map_err(|error| match error {
                    Error::Io(error) | Error::Clipboard(kd_clipboard::Error::Io(error))
                        if error.kind() == std::io::ErrorKind::NotConnected =>
                    {
                        Error::Unavailable
                    }
                    error => error,
                });
                return if matches!(result, Err(Error::Unavailable)) {
                    unavailable(&sender, &mut receiver).await
                } else {
                    result
                };
            }
            // Box before passing through the task registry so service futures do
            // not copy their network buffers across several stack frames.
            let service: std::pin::Pin<Box<dyn Future<Output = Result<()>> + Send>> = match kind {
                ChannelKind::Chat => Box::pin(chat::receive_legacy(ctx, sender, receiver)),
                #[cfg(feature = "audio")]
                ChannelKind::Audio => Box::pin(audio::serve(ctx, sender, receiver, desktop, waiting_for_desktop)),
                #[cfg(feature = "audio")]
                ChannelKind::Voice => return voice::serve(ctx, sender, receiver, desktop, waiting_for_desktop).await,
                #[cfg(feature = "screen")]
                ChannelKind::Camera => Box::pin(camera::serve(ctx, sender, receiver)),
                #[cfg(feature = "assist")]
                ChannelKind::System => Box::pin(system::serve(ctx, sender, receiver, desktop, waiting_for_desktop)),
                #[cfg(feature = "agent")]
                ChannelKind::Agent => Box::pin(agent::serve(ctx, sender, receiver)),
                #[cfg(feature = "workspace")]
                ChannelKind::Workspace => Box::pin(workspace::serve(ctx, sender, receiver, desktop, waiting_for_desktop)),
                _ => return Err(Error::Protocol("unsupported feature channel")),
            };
            if matches!(kind, ChannelKind::Chat | ChannelKind::Agent) {
                service.await
            } else {
                tokio::select! {
                    biased;
                    _ = retired(&mut desktop_available) => Ok(()),
                    result = service => result,
                }
            }
        })
    }

    #[cfg(feature = "assist")]
    pub(super) async fn clear_privacy(&self) {
        let guard = self
            .context
            .privacy
            .lock()
            .expect("privacy poisoned")
            .take();
        if let Some(guard) = guard
            && let Err(error) = tokio::task::spawn_blocking(move || drop(guard)).await
        {
            tracing::warn!(%error, "privacy cleanup worker failed");
        }
    }
    pub(crate) async fn stop(&self) {
        #[cfg(feature = "workspace")]
        self.workspace_target(None);
        self.context.tasks.stopped.store(true, Ordering::SeqCst);
        #[cfg(feature = "assist")]
        self.clear_privacy().await;
        self.context.tasks.stop().await;
    }
}

async fn serve_resource(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    kind: ChannelKind,
    lease: Option<FeatureLease>,
) -> Result<()> {
    let service: std::pin::Pin<Box<dyn Future<Output = Result<()>> + Send + '_>> = match kind {
        #[cfg(feature = "files")]
        ChannelKind::File => Box::pin(files::serve(
            ctx,
            sender,
            receiver,
            lease.as_ref().map(|v| v.files.clone()),
        )),
        ChannelKind::Clipboard if cfg!(feature = "clipboard") => Box::pin(clipboard::serve(
            ctx,
            sender,
            receiver,
            lease.as_ref().map(|v| v.clipboard.clone()),
        )),
        ChannelKind::Terminal if cfg!(feature = "terminal") => Box::pin(terminal::serve(
            ctx,
            sender,
            receiver,
            lease.as_ref().map(|v| v.terminal.clone()),
        )),
        ChannelKind::Tunnel if cfg!(feature = "tunnel") => {
            Box::pin(tunnel::serve(ctx, sender, receiver))
        }
        _ => return Err(Error::Protocol("unsupported feature channel")),
    };
    service.await
}

async fn unavailable(sender: &MessageSender, receiver: &mut MessageReceiver) -> Result<()> {
    let raw = sender.tunnel_ready();
    if !raw {
        sender
            .send_wait(message(Payload::SystemResult(wire::SystemResult {
                success: false,
                error: "unavailable".into(),
                mac_addresses: Vec::new(),
                affected_participants: None,
                error_code: wire::SystemErrorCode::Unspecified as i32,
            })))
            .await?;
    }
    sender.finish().await?;
    // Retain the receive half until the peer consumes the error and FIN. The
    // cancelled resource future has already released its native state.
    let _ = tokio::time::timeout(std::time::Duration::from_secs(2), async {
        if raw {
            while matches!(receiver.recv_raw().await, Ok(Some(_))) {}
        } else {
            while receiver.recv().await.is_ok() {}
        }
    })
    .await;
    Err(Error::Unavailable)
}
impl Drop for Features {
    fn drop(&mut self) {
        self.annotation_ended();
        self.context.tasks.stopped.store(true, Ordering::SeqCst);
        #[cfg(feature = "assist")]
        let guard = self
            .context
            .privacy
            .lock()
            .expect("privacy poisoned")
            .take();
        #[cfg(feature = "assist")]
        if let Some(guard) = guard
            && let Ok(runtime) = tokio::runtime::Handle::try_current()
        {
            runtime.spawn_blocking(move || drop(guard));
        }
        for task in self
            .context
            .tasks
            .handles
            .lock()
            .expect("feature tasks poisoned")
            .iter()
        {
            task.abort();
        }
    }
}
