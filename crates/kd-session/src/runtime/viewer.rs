use std::{
    collections::{BTreeMap, HashMap, HashSet, VecDeque},
    sync::{Arc, Weak},
    time::{Duration, Instant},
};

use kd_codec::DecodedFrame;
use kd_proto::v1::{self as wire, CloseReason, Permission, session_message::Payload};
use tokio::{
    sync::{broadcast, mpsc, oneshot, watch},
    task::JoinSet,
};

use super::collaboration::{self, PresenceClient, SessionCollaboration};
use super::game_mode::{GameModeStatus, Suggestion, game_mode_bitrate_kbps, validate_quality};
use super::secure::{RttSample, take_rtt};
use super::windows_sessions::{
    WindowsSessionCandidate, WindowsSessionPhase as Phase, WindowsSessionSelection as Selection,
    WindowsSessions, validate_candidate, validate_inventory,
};
use super::{
    MessageReceiver, MessageSender, SecureSession, SessionEnd, SessionEvent, SessionReady, message,
};
use crate::{
    Error, Result, Role,
    core::{self, ChannelKind, permissions},
};

mod app_view;
pub(super) use app_view::AppViewControl;
pub use app_view::{
    AppViewInstanceState, AppViewKeyMapping, AppViewNotice, AppViewNoticeKind, AppViewStageLayout,
    AppViewState,
};
mod keyboard;
mod presentation;
use presentation::DisplayFrames;
pub use presentation::{DisplayPresentationReceiver, PresentationFrame, VideoPresentation};
pub use presentation::{SurfaceDecodeError, SurfaceDecoder, SurfaceDecoderFactory};
mod video;

/// Owned decoded pixels and presentation metadata. Slow consumers receive the latest frame.
#[derive(Clone, Debug)]
pub struct PresentedFrame {
    pub display_id: u64,
    /// Physical-path generation that delivered this decoded frame.
    pub path_generation: u64,
    pub pixels: DecodedFrame,
    pub decode_time: Duration,
    /// Local monotonic time at the end of the decode operation.
    pub decoded_at: Instant,
    /// Encoded video payload size, without transport framing.
    pub encoded_bytes: usize,
    /// Application stage layout carried by this frame, or zero for other video.
    pub layout_generation: u64,
}

/// A single-slot frame stream; overwritten frames never block network or decode work.
#[derive(Clone)]
pub struct FrameReceiver {
    frames: watch::Receiver<Option<Arc<PresentationFrame>>>,
}
impl FrameReceiver {
    /// Waits for a decoded frame without advancing the presentation receiver.
    pub async fn wait_for_frame(&self) -> bool {
        self.frames.clone().wait_for(Option::is_some).await.is_ok()
    }

    /// Receives the newest frame, skipping any overwritten intermediate frames.
    pub async fn recv(&mut self) -> Option<Arc<PresentedFrame>> {
        loop {
            if let Some(frame) = presentation::next_frame(&mut self.frames)
                .await?
                .cpu_async()
                .await
            {
                return Some(frame);
            }
        }
    }
}

/// Latest-frame stream for a particular display, independent of other displays' throughput.
pub struct DisplayFrameReceiver(DisplayPresentationReceiver);

impl DisplayFrameReceiver {
    /// Most recent decoded frame while the display is subscribed.
    pub fn latest(&self) -> Option<Arc<PresentedFrame>> {
        self.0.latest()?.cpu()
    }

    /// Waits for a new frame for this display or the end of the session.
    pub async fn recv(&mut self) -> Option<Arc<PresentedFrame>> {
        loop {
            if let Some(frame) = self.0.recv().await?.cpu_async().await {
                return Some(frame);
            }
        }
    }
}

/// Measured viewer throughput and latency, sampled every 500 ms.
#[derive(Clone, Debug, Default)]
pub struct SessionStats {
    pub decoded_frames: u64,
    pub dropped_frames: u64,
    pub fps: f64,
    /// Decoded frames per second for each application window with a received frame.
    pub display_fps: BTreeMap<u64, f64>,
    /// Width and height of each display's latest decoded picture, in pixels.
    pub display_frame_sizes: BTreeMap<u64, (u32, u32)>,
    pub bitrate_bps: u64,
    pub rtt: Duration,
    pub mean_decode_time: Duration,
    /// Codec of the presented display, initialized from negotiation.
    pub codec: Option<wire::Codec>,
}

/// Latest cursor bitmap and visible position, including updates before subscription.
#[derive(Clone, Debug, Default)]
pub struct CursorSnapshot {
    pub shape: Option<wire::CursorShape>,
    /// None while the remote cursor is hidden or its position is still unknown.
    pub position: Option<wire::CursorPosition>,
}

enum Command {
    Input(Payload, u64, Option<oneshot::Sender<Result<()>>>),
    Keyboard(keyboard::Change, oneshot::Sender<Result<()>>),
    WindowsSession(WindowsSessionCandidate, oneshot::Sender<Selection>),
    Select(u64, oneshot::Sender<Result<()>>),
    Subscribe(Vec<u64>, oneshot::Sender<Result<()>>),
    AppWindowSubscription(wire::AppViewWindowSubscription, oneshot::Sender<Result<()>>),
    VirtualDisplay(VirtualDisplayAction, oneshot::Sender<Result<u64>>),
    MatchWindow(
        wire::MatchWindowAction,
        Option<wire::MatchWindowSize>,
        oneshot::Sender<Result<Option<wire::MatchedDisplay>>>,
    ),
    AppView(
        wire::AppViewRequest,
        oneshot::Sender<Result<wire::AppViewResult>>,
    ),
    Quality(QualityChange, oneshot::Sender<Result<()>>),
    PauseVideo(bool, oneshot::Sender<Result<()>>),
    PreferVideoCodec(
        Option<wire::Codec>,
        oneshot::Sender<Result<VideoCodecSwitchResult>>,
    ),
    #[cfg(feature = "recording")]
    Keyframe(u64),
    Close(CloseReason),
}

enum QualityChange {
    Request(wire::QualityRequest),
    GameMode { enabled: bool, fps: u32 },
}

fn game_display<'display>(
    list: &'display wire::DisplayList,
    selection: Option<&[u64]>,
) -> Option<&'display wire::Display> {
    let mut desktop = list.displays.iter().filter(|display| {
        matches!(
            display.kind(),
            wire::DisplayKind::Physical | wire::DisplayKind::Unspecified
        )
    });
    if let Some(ids) = selection {
        let id = ids.first()?;
        desktop.find(|display| display.id == *id)
    } else {
        desktop.max_by_key(|display| display.primary)
    }
}

fn positionless_input(event: Payload) -> Payload {
    use wire::positionless_input::Action;
    let action = match event {
        Payload::MouseButton(event) => Action::MouseButton(event),
        Payload::MouseWheel(event) => Action::MouseWheel(event),
        Payload::KeyEvent(event) => Action::KeyEvent(event),
        other => return other,
    };
    Payload::PositionlessInput(wire::PositionlessInput {
        action: Some(action),
    })
}

enum VirtualDisplayAction {
    Add(u32, u32),
    Remove(u64),
}

/// Local result of changing the viewer's preferred video codec.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VideoCodecSwitchResult {
    /// The preference was sent on the control stream.
    Sent,
    /// The preference can be supplied to the next connection.
    NextConnection,
}

/// Negotiated availability, active geometry and the latest failure for window matching.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MatchWindowState {
    /// Whether the host and viewer both support the feature.
    pub supported: bool,
    /// Whether the session negotiated concurrent display subscriptions during a match.
    pub multi_display: bool,
    /// Current eligibility to start or resize a match.
    pub availability: wire::VirtualDisplayStatus,
    /// Current matched display, if active.
    pub display: Option<super::MatchedDisplay>,
    /// Latest unsuccessful operation or host-initiated end reason.
    pub failure: Option<wire::VirtualDisplayStatus>,
    /// The other participant occupying window matching, when known to the host.
    pub occupant_participant_id: Option<u64>,
    /// Who took over this session's match. Cleared when this session matches again.
    pub taken_over_by_participant_id: Option<u64>,
    /// Whether the host confirmed a local desktop restoration.
    pub restored_locally: bool,
}

#[derive(Clone)]
pub(super) struct MatchWindowControl {
    commands: mpsc::WeakSender<Command>,
    supported: bool,
    takeover_supported: bool,
}

impl MatchWindowControl {
    pub(super) async fn take_over(
        &self,
        size: wire::MatchWindowSize,
    ) -> Result<super::MatchedDisplay> {
        self.request(wire::MatchWindowAction::TakeOver, Some(size))
            .await?
            .map(Into::into)
            .ok_or(Error::Protocol("missing matched display after takeover"))
    }

    async fn request(
        &self,
        action: wire::MatchWindowAction,
        size: Option<wire::MatchWindowSize>,
    ) -> Result<Option<wire::MatchedDisplay>> {
        if !self.supported
            || action == wire::MatchWindowAction::TakeOver && !self.takeover_supported
        {
            return Err(Error::VirtualDisplay(
                wire::VirtualDisplayStatus::Unsupported,
            ));
        }
        let commands = self.commands.upgrade().ok_or(Error::Closed)?;
        let (reply, received) = oneshot::channel();
        commands
            .send(Command::MatchWindow(action, size, reply))
            .await
            .map_err(|_| Error::Closed)?;
        tokio::time::timeout(Duration::from_secs(30), received)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?
    }
}

/// Commands, current inventory, permissions and measurements for a viewer driver.
#[derive(Clone)]
pub struct ViewerHandle {
    collaboration: Option<SessionCollaboration>,
    session: Weak<SecureSession>,
    commands: mpsc::Sender<Command>,
    grants: watch::Receiver<Vec<Permission>>,
    displays: watch::Receiver<Option<wire::DisplayList>>,
    presentation: VideoPresentation,
    decoder_resources: watch::Receiver<BTreeMap<u64, usize>>,
    decoded_frames: broadcast::Sender<Arc<PresentedFrame>>,
    selected: watch::Receiver<Option<Vec<u64>>>,
    multi_display: bool,
    virtual_display: bool,
    match_window: watch::Receiver<MatchWindowState>,
    match_window_control: MatchWindowControl,
    app_view: watch::Receiver<AppViewState>,
    app_view_control: AppViewControl,
    cursor: watch::Receiver<CursorSnapshot>,
    cursor_follow: bool,
    stats: watch::Receiver<SessionStats>,
    game_mode: watch::Receiver<GameModeStatus>,
    available_video_codecs: Vec<wire::Codec>,
    preferred_video_codec: watch::Receiver<Option<wire::Codec>>,
    supports_video_codec_switch: bool,
    events: broadcast::Sender<SessionEvent>,
    end: watch::Receiver<SessionEnd>,
    link_status: watch::Receiver<super::LinkStatus>,
    input_status: watch::Receiver<wire::HostInputStatus>,
    input_source: watch::Receiver<Option<wire::InputSource>>,
    input_method_supported: bool,
    keyboard_settings: watch::Receiver<keyboard::Settings>,
    windows_sessions: Option<watch::Receiver<WindowsSessions>>,
    #[cfg(feature = "recording")]
    recording: super::recording::RecordingControl,
    #[cfg(feature = "recording")]
    video_codecs: Arc<video::VideoCodecs>,
}

/// Game controls for an existing viewer session, including native-thread input.
#[derive(Clone)]
pub struct GameModeControl(ViewerHandle);

impl std::fmt::Debug for GameModeControl {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("GameModeControl")
            .finish_non_exhaustive()
    }
}

impl GameModeControl {
    /// Latest viewer game-mode status.
    pub fn status(&self) -> GameModeStatus {
        self.0.game_mode()
    }

    /// Current status and subsequent changes.
    pub fn changes(&self) -> watch::Receiver<GameModeStatus> {
        self.0.game_mode_changes()
    }

    /// Enables game mode at the given refresh rate or restores the previous quality.
    pub async fn set(&self, enabled: bool, target_fps: u32) -> Result<()> {
        self.0.set_game_mode(enabled, target_fps).await
    }

    /// Enqueues one relative delta without blocking or merging events.
    pub fn try_send_relative_mouse(&self, dx: i32, dy: i32) -> Result<()> {
        self.0.try_send_relative_mouse(dx, dy)
    }
}

/// Ordered pen input for a dedicated display with a native pen host.
#[derive(Clone)]
pub struct SecondScreenPen(ViewerHandle);

impl std::fmt::Debug for SecondScreenPen {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("SecondScreenPen")
            .finish_non_exhaustive()
    }
}

impl SecondScreenPen {
    /// Sends one pen sample on the authorized input stream.
    pub async fn send(&self, event: wire::PenEvent) -> Result<()> {
        self.0.send_input(Payload::PenEvent(event)).await
    }

    /// Releases the pen and any other held pointer or keys.
    pub async fn release(&self) -> Result<()> {
        self.0.release_input().await
    }
}

impl ViewerHandle {
    /// Game controls for this viewer connection.
    pub fn game_mode_control(&self) -> GameModeControl {
        GameModeControl(self.clone())
    }

    /// Controls and streams for the negotiated collaboration channel.
    pub fn collaboration(&self) -> Option<SessionCollaboration> {
        self.collaboration.clone()
    }

    /// Whether keyboard shortcuts are configured to use Mac modifier positions.
    pub fn mac_shortcut_mapping(&self) -> bool {
        self.keyboard_settings.borrow().mac_shortcut_mapping
    }

    /// Changes the modifier mapping after releasing held remote input in order.
    pub async fn set_mac_shortcut_mapping(&self, enabled: bool) -> Result<()> {
        self.change_keyboard(keyboard::Change::MacShortcutMapping(enabled))
            .await
    }

    /// Where text composition is currently performed.
    pub fn input_method_mode(&self) -> wire::InputMethodMode {
        self.keyboard_settings.borrow().input_method_mode
    }

    /// Changes where text composition is performed.
    pub async fn set_input_method_mode(&self, mode: wire::InputMethodMode) -> Result<()> {
        self.change_keyboard(keyboard::Change::InputMethodMode(mode))
            .await
    }

    /// Whether local keyboard and pointer forwarding is suspended.
    pub fn view_only(&self) -> bool {
        self.keyboard_settings.borrow().view_only
    }

    /// Changes whether local keyboard and pointer forwarding is suspended.
    pub async fn set_view_only(&self, enabled: bool) -> Result<()> {
        self.change_keyboard(keyboard::Change::ViewOnly(enabled))
            .await
    }

    async fn change_keyboard(&self, change: keyboard::Change) -> Result<()> {
        let (done, received) = oneshot::channel();
        self.commands
            .send(Command::Keyboard(change, done))
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)?
    }

    /// Observes the most recent input source reported by the host.
    pub fn remote_input_source(&self) -> watch::Receiver<Option<wire::InputSource>> {
        self.input_source.clone()
    }

    /// Requests the next host keyboard source when the peer supports it.
    pub async fn switch_remote_input_source(&self) -> Result<()> {
        if !self.input_method_supported {
            return Ok(());
        }
        self.send_input(Payload::SwitchInputSource(wire::SwitchInputSource {}))
            .await
    }

    /// Releases held remote keys and buttons through the ordered authorized input stream.
    pub async fn release_input(&self) -> Result<()> {
        self.send_input(Payload::InputRelease(wire::InputRelease {
            refresh_cursor: self.cursor_follow,
        }))
        .await
    }
    /// Whether the host and this controller negotiated cursor echo suppression.
    pub fn cursor_follow(&self) -> bool {
        self.cursor_follow
    }
    /// The latest validated cursor state for a view that attaches mid-session.
    pub fn cursor_snapshot(&self) -> CursorSnapshot {
        self.cursor.borrow().clone()
    }
    /// Starts local recording and returns the destination with its container extension.
    #[cfg(feature = "recording")]
    pub async fn start_recording(
        &self,
        path: impl AsRef<std::path::Path>,
    ) -> Result<std::path::PathBuf> {
        if !self.permissions().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        let codec = self
            .video_codecs
            .current(self.recording.display().unwrap_or_default())
            .ok_or(Error::Unsupported("video recording"))?;
        let path = self
            .recording
            .attach(super::RecordingFile::create(path)?, Some(codec))?
            .expect("known recording codec");
        if let Some(display) = self.recording.display()
            && self
                .commands
                .send(Command::Keyframe(display))
                .await
                .is_err()
        {
            self.recording.finish()?;
            return Err(Error::Closed);
        }
        Ok(path)
    }
    /// Attaches a prepared private recording before media starts.
    #[cfg(feature = "recording")]
    pub fn attach_recording(&self, file: super::RecordingFile) -> Result<()> {
        self.recording.attach(
            file,
            self.video_codecs
                .current(self.recording.display().unwrap_or_default()),
        )?;
        Ok(())
    }
    /// Stops local recording unless host policy requires it for this session.
    #[cfg(feature = "recording")]
    pub fn stop_recording(&self) -> Result<()> {
        self.recording.stop()
    }
    /// Whether original encoded video is currently being saved.
    #[cfg(feature = "recording")]
    pub fn is_recording(&self) -> bool {
        self.recording.active()
    }

    /// Destination of the current recording segment, once its codec is known.
    #[cfg(feature = "recording")]
    pub fn recording_path(&self) -> Option<std::path::PathBuf> {
        self.recording.path()
    }

    /// Segments opened by the last recording, available after it stops.
    #[cfg(feature = "recording")]
    pub fn recorded_paths(&self) -> Vec<std::path::PathBuf> {
        self.recording.saved()
    }

    /// Observes live decoders indexed by display ID.
    pub fn video_decoder_resources(&self) -> watch::Receiver<BTreeMap<u64, usize>> {
        self.decoder_resources.clone()
    }

    /// Checks local permissions and enqueues one ordered keyboard/pointer event.
    pub async fn send_input(&self, event: Payload) -> Result<()> {
        if !self.grants.borrow().contains(&Permission::Input) {
            return Err(Error::PermissionDenied);
        }
        if matches!(
            event,
            Payload::RelativeMouseMove(_) | Payload::PositionlessInput(_)
        ) && !self.game_mode().relative_mouse_supported
        {
            return Err(Error::Unsupported("relative mouse"));
        }
        if matches!(event, Payload::PenEvent(_)) && !self.supports_second_screen_pen() {
            return Err(Error::Unsupported("second screen pen"));
        }
        core::validate_channel(ChannelKind::Input, &message(event.clone()))?;
        let epoch = self.input_epoch()?;
        let nonblocking = matches!(
            event,
            Payload::MouseMove(_) | Payload::RelativeMouseMove(_) | Payload::MouseWheel(_)
        ) || matches!(&event, Payload::PenEvent(pen) if matches!(pen.phase(), wire::PenPhase::Move | wire::PenPhase::Hover))
            || matches!(&event, Payload::AppViewPointer(pointer) if !matches!(pointer.action, Some(wire::app_view_pointer::Action::Button(_))))
            || matches!(&event, Payload::AppViewStagePointer(stage)
                if stage.pointer.as_ref().is_some_and(|pointer|
                    !matches!(pointer.action, Some(wire::app_view_pointer::Action::Button(_)))));
        let (done, received) = if nonblocking {
            (None, None)
        } else {
            let (done, received) = oneshot::channel();
            (Some(done), Some(received))
        };
        self.commands
            .send(Command::Input(event, epoch, done))
            .await
            .map_err(|_| Error::Closed)?;
        if let Some(received) = received {
            received.await.map_err(|_| Error::Closed)?
        } else {
            Ok(())
        }
    }

    fn input_epoch(&self) -> Result<u64> {
        Ok(match &self.windows_sessions {
            Some(windows) if windows.borrow().status.phase() != Phase::Active => {
                return Err(Error::Unavailable);
            }
            Some(windows) => windows.borrow().status.input_epoch,
            None => 0,
        })
    }

    /// Enqueues one relative delta without blocking or coalescing with other events.
    pub fn try_send_relative_mouse(&self, dx: i32, dy: i32) -> Result<()> {
        let game = self.game_mode();
        if !game.relative_mouse_supported {
            return Err(Error::Unsupported("relative mouse"));
        }
        if self.keyboard_settings.borrow().view_only
            || !self.grants.borrow().contains(&Permission::Input)
        {
            return Err(Error::PermissionDenied);
        }
        if !game.enabled {
            return Err(Error::Unavailable);
        }
        let selection = self.selected.borrow();
        let display_id = self
            .displays
            .borrow()
            .as_ref()
            .and_then(|list| game_display(list, selection.as_deref()))
            .map(|display| display.id)
            .ok_or(Error::Unavailable)?;
        let event = Payload::RelativeMouseMove(wire::RelativeMouseMove { display_id, dx, dy });
        self.commands
            .try_send(Command::Input(event, self.input_epoch()?, None))
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => Error::QueueFull,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })
    }
    /// Requests one display. The host validates the inventory and View permission.
    pub async fn select_display(&self, id: u64) -> Result<()> {
        if !self.grants.borrow().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        let (reply, received) = oneshot::channel();
        self.commands
            .send(Command::Select(id, reply))
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)?
    }
    /// Codecs supported by the host encoder and viewer decoder.
    pub fn available_video_codecs(&self) -> &[wire::Codec] {
        &self.available_video_codecs
    }
    /// Current preference, with `None` selecting automatic negotiation.
    pub fn preferred_video_codec(&self) -> Option<wire::Codec> {
        *self.preferred_video_codec.borrow()
    }
    /// Whether both endpoints negotiated in-session codec switching.
    pub fn supports_video_codec_switch(&self) -> bool {
        self.supports_video_codec_switch
    }
    /// Sets the viewer preference. `None` selects from the viewer's default codec order.
    pub async fn set_preferred_video_codec(
        &self,
        codec: Option<wire::Codec>,
    ) -> Result<VideoCodecSwitchResult> {
        let preference = codec.filter(|&codec| codec != wire::Codec::Unspecified);
        let (reply, received) = oneshot::channel();
        self.commands
            .send(Command::PreferVideoCodec(preference, reply))
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)?
    }
    /// Whether this connection can subscribe to several displays at once.
    pub fn supports_multiple_displays(&self) -> bool {
        self.multi_display
    }
    /// The host's current eligibility to create remote virtual displays.
    pub fn virtual_display_status(&self) -> wire::VirtualDisplayStatus {
        self.displays
            .borrow()
            .as_ref()
            .map_or(wire::VirtualDisplayStatus::Unspecified, |list| {
                list.virtual_display_status()
            })
    }
    /// Current subscription in presentation order, with the main display first.
    pub fn subscribed_displays(&self) -> Vec<u64> {
        self.selected.borrow().clone().unwrap_or_default()
    }
    /// Observes frames for one display without consuming another display's frames.
    pub fn frames_for_display(&self, id: u64) -> DisplayFrameReceiver {
        DisplayFrameReceiver(self.presentation.for_display(id))
    }
    /// Observes individual decoded frames for diagnostics, with bounded retention.
    pub fn decoded_video_frames(&self) -> broadcast::Receiver<Arc<PresentedFrame>> {
        self.decoded_frames.subscribe()
    }
    /// Replaces the subscription set. A single display can also be selected on older hosts.
    pub async fn subscribe_displays(&self, ids: Vec<u64>) -> Result<()> {
        if !super::media::valid_display_subscription(&ids, |id| {
            is_window_display(self.displays.borrow().as_ref(), id)
        }) {
            return Err(Error::Protocol("invalid display subscription"));
        }
        if !self.grants.borrow().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        if !self.multi_display {
            return match ids.as_slice() {
                &[id] => self.select_display(id).await,
                _ => Err(Error::Unsupported("multiple displays")),
            };
        }
        let (reply, received) = oneshot::channel();
        self.commands
            .send(Command::Subscribe(ids, reply))
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)?
    }
    /// Requests a new extended display and returns its session-local ID.
    pub async fn add_virtual_display(&self, width: u32, height: u32) -> Result<u64> {
        self.virtual_display_request(VirtualDisplayAction::Add(width, height))
            .await
    }
    /// Removes the virtual display owned by this connection.
    pub async fn remove_virtual_display(&self, id: u64) -> Result<()> {
        self.virtual_display_request(VirtualDisplayAction::Remove(id))
            .await
            .map(|_| ())
    }
    async fn virtual_display_request(&self, action: VirtualDisplayAction) -> Result<u64> {
        if !self.virtual_display {
            return Err(Error::VirtualDisplay(
                wire::VirtualDisplayStatus::Unsupported,
            ));
        }
        let (reply, received) = oneshot::channel();
        self.commands
            .send(Command::VirtualDisplay(action, reply))
            .await
            .map_err(|_| Error::Closed)?;
        tokio::time::timeout(Duration::from_secs(15), received)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?
    }

    /// Observes current and future window matching state.
    pub fn match_window_changes(&self) -> watch::Receiver<MatchWindowState> {
        self.match_window.clone()
    }

    /// Starts matching the controller's viewport on a dedicated virtual display.
    pub async fn start_match_window(
        &self,
        size: wire::MatchWindowSize,
    ) -> Result<super::MatchedDisplay> {
        self.match_window_control
            .request(wire::MatchWindowAction::Start, Some(size))
            .await?
            .map(Into::into)
            .ok_or(Error::Protocol("missing matched display"))
    }

    /// Starts a match, restoring another participant's active match first if needed.
    pub async fn take_over_match_window(
        &self,
        size: wire::MatchWindowSize,
    ) -> Result<super::MatchedDisplay> {
        self.match_window_control.take_over(size).await
    }

    /// Resizes the current matched display, replacing it if needed.
    pub async fn resize_match_window(
        &self,
        size: wire::MatchWindowSize,
    ) -> Result<super::MatchedDisplay> {
        self.match_window_control
            .request(wire::MatchWindowAction::Resize, Some(size))
            .await?
            .map(Into::into)
            .ok_or(Error::Protocol("missing resized display"))
    }

    /// Ends window matching and restores the original desktop.
    pub async fn end_match_window(&self) -> Result<()> {
        self.match_window_control
            .request(wire::MatchWindowAction::End, None)
            .await
            .map(drop)
    }

    /// Requests quality targets, subject to host congestion adaptation.
    pub async fn request_quality(&self, request: wire::QualityRequest) -> Result<()> {
        self.change_quality(QualityChange::Request(request)).await
    }

    /// Stops the picture while nobody looks at it, or brings it back with a keyframe.
    /// The session stays connected, and the last picture stays where it is. Hosts that
    /// cannot pause slow down to one frame per second instead.
    pub async fn set_video_paused(&self, paused: bool) -> Result<()> {
        let (reply, result) = oneshot::channel();
        self.commands
            .send(Command::PauseVideo(paused, reply))
            .await
            .map_err(|_| Error::Closed)?;
        result.await.map_err(|_| Error::Closed)?
    }

    /// Enables desktop game mode or restores the pre-game quality request.
    pub async fn set_game_mode(&self, enabled: bool, target_fps: u32) -> Result<()> {
        if !self.game_mode().supported {
            return Err(Error::Unsupported("game mode"));
        }
        let second_screen = self
            .session
            .upgrade()
            .is_some_and(|session| session.ready().is_some_and(SessionReady::is_second_screen));
        self.change_quality(QualityChange::GameMode {
            enabled,
            fps: target_fps.clamp(30, super::game_mode::max_game_fps(second_screen)),
        })
        .await
    }

    /// Current game-mode status.
    pub fn game_mode(&self) -> GameModeStatus {
        *self.game_mode.borrow()
    }

    /// Latest game-mode status and subsequent changes.
    pub fn game_mode_changes(&self) -> watch::Receiver<GameModeStatus> {
        self.game_mode.clone()
    }

    async fn change_quality(&self, change: QualityChange) -> Result<()> {
        if !self.grants.borrow().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        let (reply, result) = oneshot::channel();
        self.commands
            .send(Command::Quality(change, reply))
            .await
            .map_err(|_| Error::Closed)?;
        result.await.map_err(|_| Error::Closed)?
    }
    /// Initiates encrypted Close, or ends locally if the physical link is down.
    pub async fn close(&self, reason: CloseReason) -> Result<()> {
        if self
            .session
            .upgrade()
            .is_some_and(|session| session.close_if_reconnecting(reason))
        {
            return Ok(());
        }
        self.commands
            .send(Command::Close(reason))
            .await
            .map_err(|_| Error::Closed)
    }
    /// Waits for the first inventory; use events to observe subsequent replacements.
    pub async fn wait_displays(&self) -> Result<wire::DisplayList> {
        let mut displays = self.displays.clone();
        loop {
            if let Some(list) = displays.borrow_and_update().clone() {
                return Ok(list);
            }
            displays.changed().await.map_err(|_| Error::Closed)?;
        }
    }
    /// Current complete permission set.
    pub fn permissions(&self) -> Vec<Permission> {
        self.grants.borrow().clone()
    }
    /// Latest termination, including an authenticated host reason.
    pub fn end(&self) -> SessionEnd {
        self.end.borrow().clone()
    }
    /// Waits for an authenticated close or abnormal disconnect, including an existing end.
    pub async fn ended(&self) -> SessionEnd {
        let mut end = self.end.clone();
        loop {
            if *end.borrow_and_update() != SessionEnd::Open {
                return end.borrow().clone();
            }
            if end.changed().await.is_err() {
                return SessionEnd::Disconnected("session driver stopped".into());
            }
        }
    }
    /// Current path health, independent of video throughput.
    pub fn link_status(&self) -> super::LinkStatus {
        *self.link_status.borrow()
    }
    /// Latest authenticated host input status; older hosts remain at ok.
    pub fn host_input_status(&self) -> wire::HostInputIssue {
        self.input_status.borrow().issue()
    }
    /// Whether the host's macOS login is locked, or absent if unreported.
    pub fn macos_screen_locked(&self) -> Option<bool> {
        self.input_status.borrow().macos_screen_locked
    }
    /// Current statistics.
    pub fn stats(&self) -> SessionStats {
        self.stats.borrow().clone()
    }
    /// Takes transport and media timings accumulated since the previous sample.
    pub fn take_diagnostics(&self) -> Option<super::SessionDiagnostics> {
        self.session.upgrade().map(|session| {
            let mut diagnostics = session.take_diagnostics();
            diagnostics.game_mode_control = Some(self.game_mode_control());
            diagnostics.video_presentation = Some(self.presentation.clone());
            diagnostics.second_screen_pen = self
                .supports_second_screen_pen()
                .then(|| SecondScreenPen(self.clone()));
            diagnostics
        })
    }

    fn supports_second_screen_pen(&self) -> bool {
        self.session.upgrade().is_some_and(|session| {
            session.ready().is_some_and(|ready| {
                ready.negotiated.second_screen_pen
                    && (ready.second_screen.is_some()
                        || ready
                            .cast
                            .as_ref()
                            .is_some_and(|cast| cast.request.second_screen.is_some()))
            })
        })
    }
    /// Subsequent session and cursor events.
    pub fn subscribe(&self) -> broadcast::Receiver<SessionEvent> {
        self.events.subscribe()
    }

    /// Observes the current Windows desktop and candidate inventory when supported.
    pub fn windows_sessions(&self) -> Option<watch::Receiver<WindowsSessions>> {
        self.windows_sessions.clone()
    }

    /// Selects or switches to one exact login from the observed inventory.
    pub async fn select_windows_session(
        &self,
        candidate: &WindowsSessionCandidate,
    ) -> Result<Selection> {
        if self.windows_sessions.is_none() {
            return Err(Error::Unsupported("Windows session selection"));
        }
        validate_candidate(candidate)?;
        let (reply, received) = oneshot::channel();
        self.commands
            .send(Command::WindowsSession(candidate.clone(), reply))
            .await
            .map_err(|_| Error::Closed)?;
        tokio::time::timeout(Duration::from_secs(65), received)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)
    }
}

enum Inbound {
    Frame(video::FrameDelivery),
    Dropped,
    Cursor(usize, Box<Payload>),
    CursorEnded,
    Error(Error),
    VideoEnded(usize),
    DecodeFailed(u64),
}

#[cfg(feature = "workspace")]
#[derive(Default)]
struct WorkspaceVideo {
    active: Option<u64>,
    latest: u64,
    pending: Option<(u64, Arc<PresentationFrame>)>,
    desktop: Option<Arc<PresentationFrame>>,
}

#[cfg(feature = "workspace")]
impl WorkspaceVideo {
    fn update(
        &mut self,
        target: Option<&wire::WorkspaceTarget>,
    ) -> Result<Option<Arc<PresentationFrame>>> {
        use super::features::workspace::{VIDEO_ID, valid_dimensions};
        if let Some(target) = target {
            let id = target.input_id;
            if id <= VIDEO_ID
                || (id <= self.latest && self.active != Some(id))
                || id >= 1 << 53
                || !target
                    .window
                    .as_ref()
                    .is_some_and(|window| window.id != 0 && window.app_id != 0)
                || !valid_dimensions(target.width, target.height)
            {
                return Err(Error::Protocol("invalid workspace target"));
            }
            self.latest = id;
            if self.active.replace(id).is_none() {
                self.desktop = None;
            }
            if self
                .pending
                .as_ref()
                .is_some_and(|(pending, _)| *pending <= id)
            {
                return Ok(self
                    .pending
                    .take()
                    .filter(|(pending, _)| *pending == id)
                    .map(|(_, frame)| frame));
            }
            Ok(None)
        } else {
            self.active = None;
            Ok(self.desktop.take())
        }
    }

    fn frame(
        &mut self,
        input_id: u64,
        frame: Arc<PresentationFrame>,
    ) -> Option<Arc<PresentationFrame>> {
        if input_id == 0 {
            if self.active.is_none() {
                return Some(frame);
            }
            self.desktop = Some(frame);
        } else if self.active == Some(input_id) {
            return Some(frame);
        } else if input_id > self.latest {
            self.pending = Some((input_id, frame));
        }
        None
    }
}

/// Viewer driver; accepts and decodes bounded video streams and forwards cursor updates.
pub struct ViewerSession {
    collaboration: Option<PresenceClient>,
    #[cfg(feature = "recording")]
    recording: super::recording::RecordingControl,
    session: Arc<SecureSession>,
    video_codecs: Arc<video::VideoCodecs>,
    commands: mpsc::Receiver<Command>,
    grants: watch::Sender<Vec<Permission>>,
    displays: watch::Sender<Option<wire::DisplayList>>,
    display_frames: watch::Sender<DisplayFrames>,
    decoded_frames: broadcast::Sender<Arc<PresentedFrame>>,
    failed_displays: HashSet<u64>,
    decoder_resources: Arc<video::DecoderResources>,
    selected: watch::Sender<Option<Vec<u64>>>,
    match_window: watch::Sender<MatchWindowState>,
    match_window_control: MatchWindowControl,
    app_view: watch::Sender<AppViewState>,
    app_windows: watch::Sender<Option<wire::AppViewWindows>>,
    app_window_lists: watch::Sender<BTreeMap<u64, wire::AppViewWindows>>,
    app_view_control: AppViewControl,
    cursor: watch::Sender<CursorSnapshot>,
    pending_cursor: Option<wire::CursorPosition>,
    cursor_follow: bool,
    stats: watch::Sender<SessionStats>,
    game_mode: watch::Sender<GameModeStatus>,
    preferred_video_codec: watch::Sender<Option<wire::Codec>>,
    codec_before_game: Option<Option<wire::Codec>>,
    frames: watch::Sender<Option<Arc<PresentationFrame>>>,
    decode_target: Arc<std::sync::Mutex<kd_codec::DecodeTarget>>,
    surface_target: presentation::SurfaceTarget,
    link_status: watch::Sender<super::LinkStatus>,
    input_status: watch::Sender<wire::HostInputStatus>,
    input_source: watch::Sender<Option<wire::InputSource>>,
    input_method_supported: bool,
    keyboard: keyboard::Keyboard,
    keyboard_settings: watch::Sender<keyboard::Settings>,
    windows_sessions: Option<watch::Sender<WindowsSessions>>,
    workers: JoinSet<()>,
    features: Option<super::features::Features>,
}

impl ViewerSession {
    /// Creates a runtime after `authenticate_viewer`, with a latest-frame presentation stream.
    pub fn new(session: SecureSession) -> Result<(Self, ViewerHandle, FrameReceiver)> {
        let session = Arc::new(session);
        let ready = session
            .ready()
            .ok_or(Error::Protocol("session is not authenticated"))?;
        if session.info().role != Role::Controller {
            return Err(Error::Protocol("not a viewer session"));
        }
        let (commands, receiver) = mpsc::channel(32);
        let grants = watch::channel(ready.permissions.clone()).0;
        let (displays, observed_displays) = watch::channel(None);
        let (display_frames, observed_display_frames) = watch::channel(HashMap::new());
        let decoded_frames = broadcast::channel(16).0;
        let (selected, observed_selection) = watch::channel(None);
        let multi_display = ready
            .negotiated
            .features
            .contains(&wire::Feature::MultiDisplay)
            && !ready.recording_required;
        let virtual_display = ready
            .negotiated
            .features
            .contains(&wire::Feature::VirtualDisplay);
        let match_supported = ready
            .negotiated
            .features
            .contains(&wire::Feature::MatchWindow);
        let (match_window, observed_match_window) = watch::channel(MatchWindowState {
            supported: match_supported,
            multi_display: match_supported
                && multi_display
                && ready
                    .negotiated
                    .features
                    .contains(&wire::Feature::MatchWindowMultiDisplay),
            availability: if !match_supported {
                wire::VirtualDisplayStatus::Unsupported
            } else if !ready.permissions.contains(&Permission::View)
                || !ready.permissions.contains(&Permission::Input)
            {
                wire::VirtualDisplayStatus::PermissionDenied
            } else {
                wire::VirtualDisplayStatus::Unspecified
            },
            display: None,
            restored_locally: false,
            failure: None,
            occupant_participant_id: None,
            taken_over_by_participant_id: None,
        });
        let match_window_control = MatchWindowControl {
            commands: commands.downgrade(),
            supported: match_supported,
            takeover_supported: ready.match_window_takeover,
        };
        let app_view_supported = ready.peer_platform == wire::Platform::Macos
            && ready.negotiated.features.contains(&wire::Feature::AppView);
        let (app_view, observed_app_view) = watch::channel(AppViewState {
            supported: app_view_supported,
            window_choice_supported: app_view_supported && ready.negotiated.app_view_window_choice,
            multi_supported: app_view_supported
                && ready.negotiated.app_view_multi
                && !ready.recording_required,
            windows_supported: app_view_supported
                && ready.negotiated.app_view_windows
                && !ready.recording_required,
            quit_application_supported: app_view_supported
                && ready.negotiated.app_view_quit
                && !ready.recording_required,
            availability: if !app_view_supported {
                wire::AppViewStatus::Unsupported
            } else if !ready.permissions.contains(&Permission::View) {
                wire::AppViewStatus::ViewDenied
            } else if !ready.permissions.contains(&Permission::Input) {
                wire::AppViewStatus::InputDenied
            } else {
                wire::AppViewStatus::Unspecified
            },
            ..Default::default()
        });
        let (app_windows, observed_windows) = watch::channel(None);
        let (app_window_lists, observed_window_lists) = watch::channel(BTreeMap::new());
        let (cursor, observed_cursor) = watch::channel(CursorSnapshot::default());
        let cursor_follow = ready
            .negotiated
            .features
            .contains(&wire::Feature::CursorFollow);
        let (stats, observed_stats) = watch::channel(SessionStats {
            codec: ready.negotiated.codec,
            ..Default::default()
        });
        let (game_mode, observed_game_mode) = watch::channel(GameModeStatus {
            supported: ready.negotiated.game_mode,
            relative_mouse_supported: ready.negotiated.relative_mouse,
            ..Default::default()
        });
        let app_view_control = AppViewControl {
            commands: commands.downgrade(),
            supported: app_view_supported,
            window_choice_supported: app_view_supported && ready.negotiated.app_view_window_choice,
            windows: observed_windows,
            all_windows: observed_window_lists,
            stats: observed_stats.clone(),
        };
        let (preferred_video_codec, observed_preferred_codec) = watch::channel(None);
        let supports_video_codec_switch = ready.supports_video_codec_switch();
        let (link_status, observed_link) =
            watch::channel(super::LinkStatus::observe(Duration::ZERO, None));
        let (input_status, observed_input) = watch::channel(wire::HostInputStatus::default());
        let (input_source, observed_source) = watch::channel(None);
        let (keyboard_settings, observed_keyboard) = watch::channel(keyboard::Settings::default());
        let input_method_supported = ready
            .negotiated
            .features
            .contains(&wire::Feature::InputMethod)
            && ready
                .negotiated
                .channels
                .contains(&wire::ChannelKind::Input);
        let keyboard = keyboard::Keyboard::new(super::media::local_platform(), ready.peer_platform);
        let (frames, observed_frames) = watch::channel(None);
        let decode_target = Arc::default();
        let surface_target = presentation::SurfaceTarget::default();
        let windows_sessions = ready
            .negotiated
            .features
            .contains(&wire::Feature::WindowsSessions)
            .then(|| watch::channel(WindowsSessions::default()).0);
        #[cfg(feature = "recording")]
        let recording = super::recording::RecordingControl::new(&session, ready.recording_required);
        let video_codecs = Arc::new(video::VideoCodecs::new(
            ready.video_fallback_codecs().collect(),
            multi_display,
            supports_video_codec_switch,
        ));
        let (collaboration, presence) = if collaboration::negotiated(&ready.negotiated) {
            let (client, api) = PresenceClient::new();
            (Some(client), Some(api))
        } else {
            (None, None)
        };
        let decoder_resources = Arc::new(video::DecoderResources::new(&session));
        let handle = ViewerHandle {
            collaboration: presence,
            session: Arc::downgrade(&session),
            #[cfg(feature = "recording")]
            recording: recording.clone(),
            #[cfg(feature = "recording")]
            video_codecs: video_codecs.clone(),
            commands,
            grants: session.permission_changes(),
            displays: observed_displays,
            presentation: VideoPresentation {
                primary: observed_frames.clone(),
                displays: observed_display_frames,
                target: Arc::clone(&decode_target),
                surface_target: surface_target.clone(),
            },
            decoded_frames: decoded_frames.clone(),
            decoder_resources: decoder_resources.active.subscribe(),
            selected: observed_selection,
            multi_display,
            virtual_display,
            match_window: observed_match_window,
            match_window_control: match_window_control.clone(),
            app_view: observed_app_view,
            app_view_control: app_view_control.clone(),
            cursor: observed_cursor,
            cursor_follow,
            stats: observed_stats,
            game_mode: observed_game_mode,
            available_video_codecs: ready.video_codecs.clone(),
            preferred_video_codec: observed_preferred_codec,
            supports_video_codec_switch,
            events: session.events.clone(),
            end: session.ended(),
            link_status: observed_link,
            input_status: observed_input,
            input_source: observed_source,
            input_method_supported,
            keyboard_settings: observed_keyboard,
            windows_sessions: windows_sessions.as_ref().map(watch::Sender::subscribe),
        };
        Ok((
            Self {
                collaboration,
                #[cfg(feature = "recording")]
                recording,
                session,
                video_codecs,
                commands: receiver,
                grants,
                displays,
                display_frames,
                decoded_frames,
                failed_displays: HashSet::new(),
                decoder_resources,
                selected,
                match_window,
                match_window_control,
                app_view,
                app_windows,
                app_window_lists,
                app_view_control,
                cursor,
                pending_cursor: None,
                cursor_follow,
                stats,
                game_mode,
                preferred_video_codec,
                codec_before_game: None,
                frames,
                decode_target,
                surface_target,
                link_status,
                input_status,
                input_source,
                input_method_supported,
                keyboard,
                keyboard_settings,
                windows_sessions,
                workers: JoinSet::new(),
                features: None,
            },
            handle,
            FrameReceiver {
                frames: observed_frames,
            },
        ))
    }

    /// Stores the preference supplied during the initial Hello exchange.
    pub fn with_preferred_video_codec(self, codec: Option<wire::Codec>) -> Self {
        self.preferred_video_codec
            .send_replace(codec.filter(|&codec| codec != wire::Codec::Unspecified));
        self
    }

    /// Prepares viewer input preferences before the input stream opens.
    pub fn with_keyboard_settings(
        self,
        mac_shortcut_mapping: bool,
        input_method_mode: wire::InputMethodMode,
        view_only: bool,
    ) -> Self {
        self.keyboard_settings.send_replace(keyboard::Settings {
            mac_shortcut_mapping,
            input_method_mode,
            view_only,
        });
        self
    }

    async fn send_input_method(
        &self,
        input: &MessageSender,
        settings: keyboard::Settings,
    ) -> Result<()> {
        if self.input_method_supported {
            input
                .send(message(Payload::SetInputMethodMode(
                    wire::SetInputMethodMode {
                        mode: settings.input_method_mode as i32,
                        view_only: settings.view_only,
                    },
                )))
                .await?;
        }
        Ok(())
    }

    async fn change_keyboard(
        &mut self,
        change: keyboard::Change,
        input: Option<&MessageSender>,
    ) -> Result<()> {
        let current = *self.keyboard_settings.borrow();
        let next = current.apply(change);
        if let Some(input) = input {
            if !current.view_only
                && (next.view_only || next.mac_shortcut_mapping != current.mac_shortcut_mapping)
            {
                input
                    .send(message(Payload::InputRelease(wire::InputRelease {
                        refresh_cursor: self.cursor_follow,
                    })))
                    .await?;
                self.keyboard.release_all();
            }
            if next.view_only != current.view_only
                || next.input_method_mode != current.input_method_mode
            {
                self.send_input_method(input, next).await?;
            }
        }
        self.keyboard_settings.send_replace(next);
        Ok(())
    }

    /// Attaches permission-aware application services.
    pub fn with_features(mut self, options: super::FeatureOptions) -> (Self, super::FeatureHandle) {
        let (features, mut handle) = super::features::Features::new(
            self.session.clone(),
            options,
            None,
            None,
            #[cfg(all(feature = "audio", feature = "recording"))]
            self.recording.clone(),
        );
        handle.match_window = Some(self.match_window_control.clone());
        handle.app_view = Some(self.app_view_control.clone());
        self.features = Some(features);
        (self, handle)
    }
    /// Runs until Close/disconnect and joins every feature reader and I/O driver.
    pub async fn run(mut self) -> Result<SessionEnd> {
        let mut link_guard = self.session.cancellation_guard();
        let mut rtt = self.session.start_heartbeat().await;
        self.workers.spawn(super::health::monitor_link(
            self.session.clone(),
            self.link_status.clone(),
        ));
        let result = match self.run_inner(&mut rtt).await {
            // A writer may stop before this driver observes the recorded session end.
            Err(Error::Closed) if self.session.end() != SessionEnd::Open => Ok(()),
            result => result,
        };
        self.disconnect_app_view();
        self.workers.abort_all();
        while self.workers.join_next().await.is_some() {}
        if result.is_err() && self.session.end() == SessionEnd::Open {
            let reason = if matches!(result, Err(Error::VideoDecode(_))) {
                CloseReason::InternalError
            } else {
                CloseReason::ProtocolError
            };
            let _ = self.session.close(reason).await;
        }
        if let Some(features) = &self.features {
            features.stop().await;
        }
        self.session.shutdown().await;
        link_guard.disarm();
        #[cfg(feature = "recording")]
        let recorded = self.recording.finish();
        result?;
        #[cfg(feature = "recording")]
        recorded?;
        Ok(self.session.end())
    }

    async fn run_inner(&mut self, rtt: &mut watch::Receiver<Option<RttSample>>) -> Result<()> {
        let ready = self
            .session
            .ready()
            .expect("authenticated constructor")
            .clone();
        let supports_video_codec_switch = ready.supports_video_codec_switch();
        let automatic_video_codec =
            super::media::default_video_codec(super::media::local_platform(), &ready.video_codecs);
        let mut announce_automatic_codec = supports_video_codec_switch
            && automatic_video_codec == ready.negotiated.codec
            && ready.video_codecs.iter().copied().any(|codec| {
                Some(codec) != automatic_video_codec && super::media::hardware_encoder_codec(codec)
            });
        let presence = collaboration::negotiated(&ready.negotiated);
        let ceiling = ready.requested_permissions;
        let mut input: Option<(MessageSender, MessageReceiver)> = None;
        if ready.permissions.contains(&Permission::Input)
            && ready
                .negotiated
                .channels
                .contains(&wire::ChannelKind::Input)
        {
            let channel = self.session.open_channel(ChannelKind::Input).await?;
            let settings = *self.keyboard_settings.borrow();
            self.send_input_method(&channel.0, settings).await?;
            input = Some(channel);
        }
        if let Some(client) = self.collaboration.take() {
            self.workers.spawn(client.run(self.session.clone()));
        }
        let sender = self.session.control_sender();
        let (incoming, mut inbound) = mpsc::channel(8);
        let mut streams = 0;
        let mut video_workers = HashMap::new();
        let mut migration = self.session.migration_status();
        let mut video_generation = migration
            .as_ref()
            .map_or(0, |status| status.borrow().generation);
        let mut cursor_candidates = 0usize;
        let mut active_cursor = None;
        let mut display_streams = HashMap::new();
        let multi_display = ready
            .negotiated
            .features
            .contains(&wire::Feature::MultiDisplay)
            && !ready.recording_required;
        let virtual_display = ready
            .negotiated
            .features
            .contains(&wire::Feature::VirtualDisplay);
        let mut virtual_requests = HashMap::<u64, oneshot::Sender<Result<u64>>>::new();
        let mut virtual_nonce = 0_u64;
        let match_state = *self.match_window.borrow();
        let match_window = match_state.supported;
        let multi_match = match_state.multi_display;
        // A macOS host can share a matched display even with single-display mobile viewers.
        let macos_host = ready.peer_platform == wire::Platform::Macos;
        let changing_displays = ready.second_screen.is_some()
            || ready
                .cast
                .as_ref()
                .is_some_and(|cast| cast.request.second_screen.is_some())
            || macos_host
            || multi_display
            || virtual_display
            || match_window
            || self.windows_sessions.is_some();
        let mut match_requests =
            HashMap::<u64, oneshot::Sender<Result<Option<wire::MatchedDisplay>>>>::new();
        let mut selection_after_match = VecDeque::new();
        let mut match_nonce = 0_u64;
        let mut match_action = wire::MatchWindowAction::Unspecified;
        let mut match_answered = true;
        let mut local_restore_notice = false;
        let app_view = self.app_view_control.supported;
        let app_view_multi = self.app_view.borrow().multi_supported;
        let mut app_requests = HashMap::new();
        let mut fallback_after_app_open = false;
        let mut app_input_controls = false;
        let mut app_focus = None;
        let mut app_nonce = 0_u64;
        let mut legacy_closed_windows = BTreeMap::new();
        let mut stage_frames = app_view::StageFrames::default();
        let (hidden_video, _) = watch::channel(HashSet::new());
        let mut display_codecs = HashMap::new();
        let mut windows_request: Option<(u64, oneshot::Sender<Selection>)> = None;
        let mut windows_nonce = 0;
        #[cfg(feature = "workspace")]
        let workspace = ready
            .negotiated
            .channels
            .contains(&wire::ChannelKind::Workspace);
        #[cfg(feature = "workspace")]
        let mut window_video = WorkspaceVideo::default();
        let mut sampled = Instant::now();
        let mut displays_sampled = sampled;
        let mut count = 0_u64;
        let mut display_counts = HashMap::<u64, u64>::new();
        let mut bytes = 0_u64;
        let mut decode_us = 0_u128;
        let mut stats = self.stats.borrow().clone();
        let mut ordinary_quality = wire::QualityRequest {
            automatic: true,
            ..Default::default()
        };
        let mut requested_quality = ordinary_quality;
        let mut game_suggestion = Suggestion::default();
        let mut direct_path = self.session.migration_status().map_or_else(
            || {
                matches!(
                    self.session.metrics().kind,
                    kd_transport::TransportKind::Quic | kd_transport::TransportKind::Tcp
                )
            },
            |status| {
                status.borrow().connected
                    && status.borrow().preference != super::PathPreference::Relay
            },
        );
        let mut tick = tokio::time::interval(Duration::from_millis(500));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut end = self.session.ended();
        let mut commands_open = true;
        loop {
            if *end.borrow() != SessionEnd::Open {
                self.stats.send_replace(stats);
                return Ok(());
            }
            if announce_automatic_codec && self.grants.borrow().contains(&Permission::View) {
                announce_automatic_codec = false;
                if self.preferred_video_codec.borrow().is_none() {
                    sender
                        .send(video_codec_preference(wire::Codec::Unspecified))
                        .await?;
                }
            }
            let window_epoch = self.windows_sessions.as_ref().map_or(0, |windows| {
                let windows = windows.borrow();
                if windows.status.phase() == Phase::Active {
                    windows.status.input_epoch
                } else {
                    0
                }
            });
            let desktop_active = self.windows_sessions.is_none() || window_epoch != 0;
            tokio::select! {
                status = super::migration::next_status(&mut migration) => {
                    direct_path = status.connected && status.preference != super::PathPreference::Relay;
                    if status.generation != video_generation {
                        video_generation = status.generation;
                        stats.rtt = Duration::ZERO;
                        video_workers.retain(|_, (generation, worker): &mut (u64, tokio::task::AbortHandle)| { if *generation < status.generation { worker.abort(); false } else { true } });
                        display_streams.clear();
                        self.display_frames.send_replace(HashMap::new());
                        for feedback in self.video_codecs.retry_requests() {
                            sender.send(message(Payload::VideoFeedback(feedback))).await?;
                        }
                        #[cfg(feature = "workspace")]
                        {
                            window_video.pending = None;
                            window_video.desktop = None;
                            if window_video.active.is_some() {
                                sender.send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                                    display_id: super::features::workspace::VIDEO_ID,
                                }))).await?;
                            }
                        }
                        let displays = self.displays.borrow().clone();
                        if let Some(displays) = displays {
                            for display in displays.displays {
                                sender.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id: display.id }))).await?;
                            }
                        }
                    }
                }
                control = self.session.recv_control() => {
                    let control = match control { Ok(control) => control, Err(_) if self.session.end() != SessionEnd::Open => return Ok(()), Err(error) => return Err(error) };
                    match control.payload {
                        None => {}, Some(Payload::Close(_)) => return Ok(()),
                        Some(Payload::Pong(_)) => {},
                        Some(Payload::HostInputStatus(status)) if ready.session_health => {
                            let previous = *self.input_status.borrow();
                            let mut status = status;
                            if wire::HostInputIssue::try_from(status.issue).is_err() {
                                status.issue = previous.issue;
                            }
                            if previous != status {
                                self.input_status.send_replace(status);
                                if previous.issue != status.issue {
                                    let _ = self.session.events.send(SessionEvent::HostInputStatus(status.issue()));
                                }
                                if previous.macos_screen_locked != status.macos_screen_locked {
                                    let _ = self.session.events.send(SessionEvent::MacosScreenLocked(status.macos_screen_locked));
                                }
                            }
                        }
                        Some(Payload::InputSourceStatus(status)) => {
                            if self.input_method_supported && self.grants.borrow().contains(&Permission::Input) {
                                self.input_source.send_if_modified(|current| {
                                    if *current == status.current { return false; }
                                    *current = status.current;
                                    true
                                });
                            }
                        }
                        Some(Payload::DisplayList(list)) => {
                            validate_displays(&list, ready.negotiated.app_view_windows)?;
                            if app_view { self.update_app_view_availability(&list); }
                            if match_window {
                                self.match_window.send_if_modified(|state| {
                                    let availability = list.match_window_status();
                                    let occupant = list.match_window_occupant_participant_id.filter(|&id|
                                        id != 0 && availability == wire::VirtualDisplayStatus::Occupied);
                                    if state.availability == availability && state.occupant_participant_id == occupant { return false; }
                                    state.availability = availability;
                                    state.occupant_participant_id = occupant;
                                    true
                                });
                            }
                            let present = |id: u64| list.displays.iter().any(|display| display.id == id);
                            display_codecs.retain(|id, _| *id >= 1 << 40 || present(*id));
                            stage_frames.retain(present);
                            let selection = self.selected.borrow().clone();
                            if match_answered && desktop_active && self.grants.borrow().contains(&Permission::View)
                                && changing_displays
                                && self.app_view.borrow().display.as_ref().is_none_or(|app| present(app.id))
                                && self.match_window.borrow().display.is_none_or(|matched|
                                    multi_match && present(matched.id))
                            {
                                let mut retained: Vec<_> = selection.iter().flatten().copied().filter(|&id| present(id)).collect();
                                let mut fallback = (retained.is_empty()
                                    && self.app_view.borrow().display.as_ref().is_none_or(|app| !app.seamless)
                                    && selection.as_ref().map_or(self.windows_sessions.is_some(), |ids| !ids.is_empty()))
                                    .then(|| primary_display(&list));
                                if fallback.is_some() && app_requests.values().any(|(action, _)| {
                                    matches!(action, wire::AppViewAction::Start | wire::AppViewAction::TakeOver)
                                }) {
                                    // A shared app display can disappear before the new app
                                    // result arrives. A desktop selection here would replace
                                    // the subscription installed by the host for that result.
                                    fallback_after_app_open = true;
                                    fallback = None;
                                }
                                if let Some(id) = fallback { retained.push(id); }
                                if let Some(selection) = selection.or_else(|| self.windows_sessions.as_ref().map(|_| Vec::new()))
                                    && selection != retained
                                {
                                    self.set_selected(retained);
                                }
                                if let Some(display_id) = fallback {
                                    sender.send(message(Payload::SelectDisplay(wire::SelectDisplay { display_id }))).await?;
                                }
                            }
                            self.video_codecs.retain(|id| id >= 1 << 40 || present(id));
                            self.failed_displays.retain(|&id| id == 1 << 40 || present(id));
                            self.displays.send_replace(Some(list.clone()));
                            let _ = self.session.events.send(SessionEvent::Displays(list));
                            if let Some(position) = self.pending_cursor.take() {
                                self.cursor_event(Payload::CursorPosition(position))?;
                            }
                        }
                        Some(Payload::DisplayStreamFailure(failure)) if multi_display => {
                            if failure.display_id != 0 && failure.status() != wire::DisplayStreamStatus::Unspecified {
                                self.display_failed(failure);
                            }
                        }
                        Some(Payload::VirtualDisplayResult(result)) if virtual_display || presence => {
                            if let Some(reply) = virtual_requests.remove(&result.request_id) {
                                let status = result.status();
                                let outcome = match status {
                                    wire::VirtualDisplayStatus::Success if result.display_id != 0 => Ok(result.display_id),
                                    wire::VirtualDisplayStatus::Success | wire::VirtualDisplayStatus::Unspecified => Err(Error::Protocol("invalid virtual display response")),
                                    wire::VirtualDisplayStatus::ControlRequired => Err(Error::ControlRequired),
                                    status => Err(Error::VirtualDisplay(status)),
                                };
                                let _ = reply.send(outcome);
                            }
                        }
                        Some(Payload::MatchWindowResult(result)) if match_window => {
                            use wire::MatchWindowAction::{End, Resize, Start, TakeOver};
                            let status = result.status();
                            if result.request_id == 0 && status == wire::VirtualDisplayStatus::Success
                                && result.display.is_none() && result.subscription.is_none() {
                                local_restore_notice = true;
                                continue;
                            }
                            let reply = match_requests.remove(&result.request_id);
                            let superseded = result.request_id != 0 && result.request_id != match_nonce;
                            // An abandoned start may leave a display no one is using.
                            // A late resize still belongs to the active match.
                            let abandoned_start = result.request_id != 0 && result.request_id == match_nonce
                                && matches!(match_action, Start | TakeOver)
                                && reply.as_ref().is_none_or(oneshot::Sender::is_closed);
                            if status == wire::VirtualDisplayStatus::Success && result.display.is_some()
                                && (abandoned_start || superseded && match_action == End && match_answered) {
                                // An End already on the control stream covers earlier replies.
                                // Once it has answered, a late success needs its own cleanup.
                                match_nonce += 1;
                                match_action = End;
                                match_answered = false;
                                sender.send(message(Payload::MatchWindowRequest(wire::MatchWindowRequest {
                                    request_id: match_nonce, action: End as i32, size: None,
                                }))).await?;
                                continue;
                            }
                            // If another resize is already pending, a successful earlier resize
                            // can still be the layout the host keeps when the newer one fails.
                            let interim_resize = superseded && match_action == Resize && !match_answered
                                && status == wire::VirtualDisplayStatus::Success
                                && result.display.is_some() && result.subscription.is_some();
                            if superseded && !interim_resize {
                                if let Some(reply) = reply { let _ = reply.send(Err(Error::Unavailable)); }
                                continue;
                            }
                            if result.request_id != 0 && !superseded { match_answered = true; }
                            let response = self.update_match_window(&result, multi_match, std::mem::take(&mut local_restore_notice))?;
                            let restored = result.request_id != 0 && match_action == End
                                && result.display.is_none()
                                && (result.subscription.is_some()
                                    || matches!(status, wire::VirtualDisplayStatus::Success | wire::VirtualDisplayStatus::NotFound));
                            if restored {
                                self.frames.send_replace(None);
                                self.display_frames.send_modify(|frames| frames.retain(|id, _| *id >= 1 << 40));
                            }
                            if result.subscription.is_some() || restored {
                                let selected = self.selected.borrow().clone().unwrap_or_default();
                                if result.subscription.is_some_and(|subscription| selected != subscription.display_ids) {
                                    sender.send(message(Payload::SubscribeDisplays(wire::SubscribeDisplays {
                                        display_ids: selected.clone(), ..Default::default() }))).await?;
                                }
                                // The first keyframe can arrive on Video before this control reply.
                                for display_id in selected {
                                    sender.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id }))).await?;
                                }
                            }
                            if let Some(reply) = reply {
                                let _ = reply.send(if superseded { Err(Error::Unavailable) } else { response });
                            }
                        }
                        Some(payload @ (Payload::AppViewResult(_) | Payload::AppViewMultiResult(_)))
                            if app_view && (matches!(payload, Payload::AppViewMultiResult(_)) == app_view_multi) => {
                            let (Payload::AppViewResult(mut result) | Payload::AppViewMultiResult(mut result)) = payload else { unreachable!() };
                            if !app_input_controls && result.input_controls {
                                app_input_controls = true;
                                if let Some(display_id) = app_focus {
                                    // A controller can report focus before the first host inventory arrives.
                                    app_nonce += 1;
                                    let action = wire::AppViewAction::FocusDisplay;
                                    let stream = input.as_ref().map_or(&sender, |(stream, _)| stream);
                                    stream.send(message(Payload::AppViewRequest(wire::AppViewRequest {
                                        request_id: app_nonce, action: action as i32, display_id,
                                        input_controls: true,
                                        ..Default::default()
                                    }))).await?;
                                    app_requests.insert(app_nonce, (action, oneshot::channel().0));
                                }
                            }
                            if let Some(notice) = result.notice.take() {
                                if let Ok(notice) = AppViewNotice::try_from(*notice) {
                                    let _ = self.session.events.send(SessionEvent::AppViewNotice(notice));
                                }
                                continue;
                            }
                            let pending = app_requests.remove(&result.request_id);
                            if ready.negotiated.app_view_window_choice
                                && result.status() == wire::AppViewStatus::Success
                                && let Some(catalog) = &mut result.window_catalog
                            {
                                app_view::validate_app_window_catalog(catalog)?;
                                if result.request_id == 0 {
                                    self.update_app_window_catalog(result.app_view_id, result.window_catalog.take().expect("window catalog"));
                                    continue;
                                }
                            }
                            if result.display.is_some() && matches!(pending, Some((wire::AppViewAction::Start | wire::AppViewAction::TakeOver, _))) {
                                for command in selection_after_match.drain(..) {
                                    if let Command::Select(_, reply) | Command::Subscribe(_, reply) = command {
                                        let _ = reply.send(Ok(()));
                                    }
                                }
                            }
                            let response_only = match pending.as_ref().map(|(action, _)| *action) {
                                Some(wire::AppViewAction::FocusDisplay | wire::AppViewAction::Window
                                    | wire::AppViewAction::ProbeDrag | wire::AppViewAction::ListWindows) => true,
                                Some(wire::AppViewAction::OpenWindows) => result.end_reason() == wire::AppViewEndReason::Unspecified,
                                _ => false,
                            };
                            if !response_only {
                                let previous = self.app_view_display(result.app_view_id).map(|display| display.id);
                                self.update_app_view(&result, &sender).await?;
                                if result.subscription.is_some() {
                                    fallback_after_app_open = false;
                                }
                                if self.app_view_display(result.app_view_id).is_none() {
                                    legacy_closed_windows.retain(|&(app, _), _| app != result.app_view_id);
                                }
                                self.refresh_legacy_closed_windows(&mut legacy_closed_windows, &hidden_video).await?;
                                if previous.is_some() && app_focus == Some(previous) {
                                    app_focus = Some(self.app_view_display(result.app_view_id).map(|display| display.id));
                                }
                            }
                            if let Some((_, reply)) = pending {
                                if app_requests.is_empty() && std::mem::take(&mut fallback_after_app_open)
                                    && desktop_active && self.grants.borrow().contains(&Permission::View)
                                    && self.selected.borrow().as_ref().is_some_and(Vec::is_empty)
                                {
                                    let fallback = self.displays.borrow().as_ref().map(primary_display);
                                    if let Some(display_id) = fallback {
                                        self.set_selected(vec![display_id]);
                                        sender.send(message(Payload::SelectDisplay(wire::SelectDisplay { display_id }))).await?;
                                    }
                                }
                                let response = match result.status() {
                                    wire::AppViewStatus::Success => Ok(result),
                                    status => Err(Error::AppView(status)),
                                };
                                let _ = reply.send(response);
                            }
                        }
                        Some(Payload::AppViewWindows(snapshot)) if ready.negotiated.app_view_windows => {
                            let (replacement, mut added) = self.update_app_windows(snapshot, ready.negotiated.app_view_stage)?;
                            let (new_stage, pending) = stage_frames.update(self.app_window_lists.borrow().values());
                            if let Some(frame) = pending {
                                self.present_display_frame(frame, multi_display).await;
                            } else if let Some(id) = new_stage
                                && self.selected.borrow().as_ref().is_some_and(|ids| ids.contains(&id))
                            {
                                added.push(id);
                            }
                            if let Some(display_ids) = replacement {
                                sender.send(message(Payload::SubscribeDisplays(wire::SubscribeDisplays { display_ids, ..Default::default() }))).await?;
                            }
                            // Video can arrive before the control snapshot. Request a keyframe after
                            // selecting the new streams so a still window recovers its first frame.
                            for display_id in added {
                                sender.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id }))).await?;
                            }
                            self.refresh_legacy_closed_windows(&mut legacy_closed_windows, &hidden_video).await?;
                        }
                        Some(Payload::AppViewDrag(_)) => {}
                        Some(Payload::AppViewNotification(notification)) if ready.negotiated.app_view_notifications => {
                            if notification.sequence != 0
                                && notification.app_name.len() <= super::MAX_APP_NAME_BYTES
                                && notification.title.len() <= super::MAX_APP_NOTIFICATION_TITLE_BYTES
                                && notification.body.len() <= super::MAX_APP_NOTIFICATION_BODY_BYTES
                                && self.app_view_display(notification.app_view_id).is_some()
                                && self.grants.borrow().contains(&Permission::View)
                            {
                                let _ = self.session.events.send(SessionEvent::AppViewNotification(notification));
                            }
                        }
                        Some(Payload::AppViewBadge(badge)) if ready.negotiated.app_view_notifications => {
                            if badge.text.len() <= super::MAX_APP_BADGE_BYTES
                                && self.app_view_display(badge.app_view_id).is_some()
                                && self.grants.borrow().contains(&Permission::View)
                            {
                                let _ = self.session.events.send(SessionEvent::AppViewBadge(badge));
                            }
                        }
                        Some(Payload::AppViewCaret(caret)) if ready.negotiated.app_view_input_details || ready.negotiated.app_view_single_display => {
                            if self.grants.borrow().contains(&Permission::View)
                                && self.grants.borrow().contains(&Permission::Input)
                                && self.app_view_caret_is_current(&caret)
                            {
                                let _ = self.session.events.send(SessionEvent::AppViewCaret(caret));
                            }
                        }
                        Some(Payload::AppViewFiles(selection)) if ready.negotiated.app_view_input_details => {
                            #[cfg(feature = "files")]
                            if let Some(features) = &self.features
                                && (selection.action() != wire::AppViewFilesAction::Offer || self.app_file_display_is_current(selection.display_id))
                                && features.app_files().update_app_files(&selection)
                            {
                                let _ = self.session.events.send(SessionEvent::AppViewFiles(selection));
                            }
                            #[cfg(not(feature = "files"))]
                            let _ = selection;
                        }
                        Some(Payload::AppViewCaret(_) | Payload::AppViewFiles(_)) => {}
                        Some(Payload::WindowsSessionList(list)) if self.windows_sessions.is_some() => {
                            validate_inventory(&list.candidates)?;
                            self.update_windows(|state| state.candidates = list.candidates);
                        }
                        Some(Payload::WindowsSessionStatus(status)) if self.windows_sessions.is_some() => {
                            let epoch = match status.phase() {
                                Phase::Active if status.input_epoch > 0 && status.current.as_ref().is_some_and(super::windows_sessions::selectable) => status.input_epoch,
                                Phase::Choosing if status.current.is_none() && status.input_epoch == 0 => 0,
                                Phase::Disconnected if status.current.as_ref().is_some_and(|candidate| !super::windows_sessions::selectable(candidate)) => 0,
                                Phase::Unavailable => 0,
                                _ => return Err(Error::Protocol("invalid Windows session status")),
                            };
                            if let Some(current) = &status.current { validate_candidate(current)?; }
                            if epoch != window_epoch {
                                self.displays.send_replace(None);
                                self.selected.send_replace(None);
                                self.display_frames.send_replace(HashMap::new());
                                self.video_codecs.retain(|id| id >= 1 << 40);
                                self.failed_displays.retain(|&id| id == 1 << 40);
                                display_codecs.retain(|id, _| *id >= 1 << 40);
                                display_streams.retain(|id, _| *id >= 1 << 40);
                                self.pending_cursor = None;
                                self.cursor.send_replace(CursorSnapshot::default());
                                let _ = self.session.events.send(SessionEvent::CursorHidden);
                                #[cfg(feature = "workspace")]
                                {
                                    let _ = window_video.update(None)?;
                                    window_video.pending = None;
                                    if let Some(features) = &self.features { features.workspace_target(None); }
                                }
                            }
                            self.session.set_windows_epoch(epoch);
                            if epoch != 0 && epoch != window_epoch && let Some((input, _)) = &input {
                                input.send(message(Payload::WindowsSessionEpoch(wire::WindowsSessionEpoch { epoch }))).await?;
                            }
                            self.update_windows(|state| state.status = status);
                        }
                        Some(Payload::WindowsSessionResult(result)) if self.windows_sessions.is_some() => {
                            let selection = Selection::try_from(result.selection).ok().filter(|value| *value != Selection::Unspecified)
                                .ok_or(Error::Protocol("unknown Windows selection result"))?;
                            if let Some((request, reply)) = windows_request.take() {
                                if request != result.request_id { return Err(Error::Protocol("unexpected Windows selection result")); }
                                let _ = reply.send(selection);
                            }
                        }
                        #[cfg(feature = "workspace")]
                        Some(Payload::WorkspaceTargetUpdate(update)) if workspace => {
                            let pending = window_video.update(update.target.as_ref())?;
                            if let Some(features) = &self.features {
                                features.workspace_target(update.target);
                            }
                            if desktop_active && self.grants.borrow().contains(&Permission::View) && let Some(frame) = pending {
                                self.frames.send_replace(Some(frame));
                            }
                        }
                        Some(Payload::Permissions(update)) => {
                            let updated = permissions(&update.granted_permissions)?;
                            let had_input = self.grants.borrow().contains(&Permission::Input);
                            if updated.iter().any(|grant| !ceiling.contains(grant)) { return Err(Error::Protocol("host expanded original authorization")); }
                            if updated.contains(&Permission::Input) && input.is_none()
                                && ready.negotiated.channels.contains(&wire::ChannelKind::Input) {
                                input = Some(self.session.open_channel(ChannelKind::Input).await?);
                                if window_epoch != 0 && let Some((input, _)) = &input {
                                    input.send(message(Payload::WindowsSessionEpoch(wire::WindowsSessionEpoch { epoch: window_epoch }))).await?;
                                }
                            }
                            if updated.contains(&Permission::Input) && !had_input && let Some((input, _)) = &input {
                                let settings = *self.keyboard_settings.borrow();
                                self.send_input_method(input, settings).await?;
                            }
                            if !updated.contains(&Permission::Input) && had_input {
                                self.keyboard.release_all();
                                self.input_source.send_replace(None);
                            }
                            if !updated.contains(&Permission::View) {
                                self.frames.send_replace(None);
                                self.display_frames.send_replace(HashMap::new());
                            }
                            if match_window && (!updated.contains(&Permission::View) || !updated.contains(&Permission::Input)) {
                                self.match_window.send_if_modified(|state| {
                                    if state.availability == wire::VirtualDisplayStatus::PermissionDenied && state.occupant_participant_id.is_none() { return false; }
                                    state.availability = wire::VirtualDisplayStatus::PermissionDenied;
                                    state.occupant_participant_id = None;
                                    true
                                });
                            }
                            if app_view && (!updated.contains(&Permission::View) || !updated.contains(&Permission::Input)) {
                                let status = if updated.contains(&Permission::View) { wire::AppViewStatus::InputDenied } else { wire::AppViewStatus::ViewDenied };
                                self.update_app_view_availability(&wire::DisplayList { app_view_status: status as i32, ..Default::default() });
                            }
                            if self.cursor_follow && !updated.contains(&Permission::View) {
                                self.pending_cursor = None;
                                self.cursor.send_replace(CursorSnapshot::default());
                                let _ = self.session.events.send(SessionEvent::CursorHidden);
                            }
                            self.session.update_permissions(updated.clone());
                            let _ = self.session.events.send(SessionEvent::Permissions(self.session.permissions()));
                            self.grants.send_replace(updated);
                        }
                        _ => return Err(Error::Protocol("unexpected viewer control message")),
                    }
                }
                channel = self.session.accept_channel() => {
                    let (kind, channel_sender, receiver) = match channel { Ok(channel) => channel, Err(_) if self.session.end() != SessionEnd::Open => return Ok(()), Err(error) => return Err(error) };
                    if !matches!(kind, ChannelKind::Video | ChannelKind::Cursor) && let Some(features) = &self.features {
                        let _ = features.accept((kind, channel_sender, receiver));
                        continue;
                    }
                    match kind {
                        ChannelKind::Video if ready.negotiated.channels.contains(&wire::ChannelKind::Video) && video_workers.len() < 20 => {
                            let mut receiver = receiver;
                            if changing_displays { receiver.allow_orderly_finish(); }
                            streams += 1;
                            if ready.negotiated.codec.is_none() { return Err(Error::Protocol("video was not negotiated")); }
                            let incoming = incoming.clone();
                            let session = self.session.clone();
                            let video_codecs = self.video_codecs.clone();
                            let channel = streams;
                            let generation = receiver.video_generation();
                            let selection = self.selected.subscribe();
                            let hidden = hidden_video.subscribe();
                            let target = self.decode_target.clone();
                            let surface_target = self.surface_target.clone();
                            let diagnostic_frames = self.decoded_frames.clone();
                            let decoder_resources = self.decoder_resources.clone();
                            #[cfg(feature = "recording")]
                            let recording = self.recording.clone();
                            let worker = self.workers.spawn(async move {
                                let _keepalive = channel_sender;
                                if let Err(error) = video::receive((channel, receiver), &session, &video_codecs, (&incoming, diagnostic_frames, target, surface_target, decoder_resources), (selection, hidden), #[cfg(feature = "recording")] recording, video::StreamDecoder::create).await
                                    && !matches!(error, Error::ChannelReplaced | Error::EmptyChannel) { let _ = incoming.send(Inbound::Error(error)).await; }
                                let _ = incoming.send(Inbound::VideoEnded(channel)).await;
                            });
                            video_workers.insert(channel, (generation, worker));
                        }
                        ChannelKind::Cursor if cursor_candidates < 16 && ready.negotiated.channels.contains(&wire::ChannelKind::Cursor) => {
                            cursor_candidates += 1;
                            streams += 1;
                            let channel=streams;
                            let incoming = incoming.clone();
                            self.workers.spawn(async move {
                                let _keepalive = channel_sender;
                                let mut receiver = receiver;
                                loop {
                                    match receiver.recv().await {
                                        Ok(message) => if let Some(payload) = message.payload && incoming.send(Inbound::Cursor(channel,Box::new(payload))).await.is_err() { return; },
                                        Err(Error::EmptyChannel) => { let _ = _keepalive.finish().await; let _ = incoming.send(Inbound::CursorEnded).await; return; },
                                        Err(error) => { let _ = incoming.send(Inbound::Error(error)).await; return; }
                                    }
                                }
                            });
                        }
                        _ => return Err(Error::Protocol("unexpected viewer feature channel")),
                    }
                }
                datagram = self.session.recv_datagram() => {
                    match datagram {
                        Ok(wire::SessionMessage { payload: Some(Payload::CursorPosition(position)) }) => {
                            #[cfg(feature = "workspace")]
                            if window_video.active.is_some() { continue; }
                            if desktop_active && self.grants.borrow().contains(&Permission::View) {
                                self.cursor_event(Payload::CursorPosition(position))?;
                            }
                        }
                        Ok(_) => return Err(Error::Protocol("unexpected viewer datagram")),
                        Err(Error::Transport(_)) if self.session.end() != SessionEnd::Open => return Ok(()),
                        Err(Error::Transport(error)) => return Err(error.into()),
                        Err(_) => {},
                    }
                }
                command = async {
                    if match_requests.is_empty() && app_requests.is_empty() && let Some(command) = selection_after_match.pop_front() {
                        Some(command)
                    } else {
                        self.commands.recv().await
                    }
                }, if commands_open || (match_requests.is_empty() && app_requests.is_empty() && !selection_after_match.is_empty()) => {
                    match command {
                        Some(Command::Input(event, epoch, done)) => {
                            let stale_pointer = self.windows_sessions.is_some() && matches!(&event, Payload::MouseMove(movement)
                                if movement.display_id < 1 << 40 && !self.displays.borrow().as_ref().is_some_and(|list| list.displays.iter().any(|display| display.id == movement.display_id)));
                            let mut settings = *self.keyboard_settings.borrow();
                            if app_input_controls && app_focus.flatten().is_some_and(|id| {
                                self.displays.borrow().as_ref().is_some_and(|list| list.displays.iter().any(|d| d.id == id && matches!(d.kind(), wire::DisplayKind::AppView | wire::DisplayKind::AppViewWindow)))
                            }) {
                                settings.mac_shortcut_mapping = false;
                            }
                            let game_input = {
                                let game = self.game_mode.borrow();
                                game.enabled && game.relative_mouse_supported
                            };
                            let relative_only = matches!(event, Payload::RelativeMouseMove(_) | Payload::PositionlessInput(_));
                            let result = if settings.view_only || !self.grants.borrow().contains(&Permission::Input) { Err(Error::PermissionDenied) }
                                else if !desktop_active || epoch != window_epoch || stale_pointer || (relative_only && !game_input) { Err(Error::Unavailable) }
                                else if let Some((sender, _receiver)) = &input {
                                    if let Some(event) = self.keyboard.input(settings, event) {
                                        let event = if game_input && matches!(&event, Payload::MouseButton(_) | Payload::MouseWheel(_) | Payload::KeyEvent(_)) {
                                            let selection = self.selected.borrow();
                                            let displays = self.displays.borrow();
                                            if displays.as_ref().and_then(|list| game_display(list, selection.as_deref())).is_some() {
                                                positionless_input(event)
                                            } else { event }
                                        } else { event };
                                        sender.send(message(event)).await
                                    } else { Ok(()) }
                                }
                                else { Err(Error::PermissionDenied) };
                            if let Some(done) = done { let _ = done.send(result); }
                        }
                        Some(Command::Keyboard(change, done)) => {
                            let input = input.as_ref().map(|(sender, _)| sender)
                                .filter(|_| desktop_active && self.grants.borrow().contains(&Permission::Input));
                            let _ = done.send(self.change_keyboard(change, input).await);
                        }
                        Some(Command::WindowsSession(candidate, reply)) => {
                            if windows_request.is_some() { let _ = reply.send(Selection::Busy); continue; }
                            windows_nonce += 1;
                            sender.send(message(Payload::SelectWindowsSession(wire::SelectWindowsSession {
                                request_id: windows_nonce, id: candidate.id, key: candidate.key,
                            }))).await?;
                            windows_request = Some((windows_nonce, reply));
                        }
                        #[cfg(feature = "recording")]
                        Some(Command::Keyframe(id)) => { sender.send(message(Payload::KeyframeRequest(wire::KeyframeRequest { display_id: id }))).await?; }
                        Some(Command::Select(id, reply)) => {
                            if !desktop_active || !self.grants.borrow().contains(&Permission::View) {
                                let _ = reply.send(Err(Error::Unavailable));
                                continue;
                            }
                            if !match_answered || !multi_match && self.match_window.borrow().display.is_some() {
                                let _ = reply.send(Ok(()));
                                continue;
                            }
                            if !app_requests.is_empty() {
                                if selection_after_match.len() >= 16 {
                                    let _ = reply.send(Err(Error::QueueFull));
                                } else {
                                    selection_after_match.push_back(Command::Select(id, reply));
                                }
                                continue;
                            }
                            let id = match self.displays.borrow().as_ref() {
                                Some(list) if list.displays.iter().any(|display| display.id == id) => id,
                                // The initial selection may have raced a display-list update.
                                Some(list) if macos_host && self.selected.borrow().is_none() => primary_display(list),
                                _ => {
                                    let _ = reply.send(Err(kd_capture::CaptureError::DisplayNotFound(id.to_string()).into()));
                                    continue;
                                }
                            };
                            self.video_codecs.retry_displays(&[id]);
                            self.set_selected(vec![id]);
                            sender.send(message(Payload::SelectDisplay(wire::SelectDisplay { display_id: id }))).await?;
                            let _ = reply.send(Ok(()));
                        }
                        Some(Command::Subscribe(ids, reply)) => {
                            if !desktop_active || !self.grants.borrow().contains(&Permission::View) {
                                let _ = reply.send(Err(Error::PermissionDenied));
                                continue;
                            }
                            if !match_answered || !multi_match && self.match_window.borrow().display.is_some() {
                                let _ = reply.send(Ok(()));
                                continue;
                            }
                            if !app_requests.is_empty() {
                                if selection_after_match.len() >= 16 {
                                    let _ = reply.send(Err(Error::QueueFull));
                                } else {
                                    selection_after_match.push_back(Command::Subscribe(ids, reply));
                                }
                                continue;
                            }
                            if !self.displays.borrow().as_ref().is_some_and(|list| {
                                ids.iter().all(|id| list.displays.iter().any(|display| display.id == *id))
                            }) {
                                let _ = reply.send(Err(Error::Protocol("unknown subscribed display")));
                                continue;
                            }
                            self.video_codecs.retry_displays(&ids);
                            self.set_selected(ids.clone());
                            sender.send(message(Payload::SubscribeDisplays(wire::SubscribeDisplays { display_ids: ids, ..Default::default() }))).await?;
                            let _ = reply.send(Ok(()));
                        }
                        Some(Command::AppWindowSubscription(update, reply)) => {
                            if !self.grants.borrow().contains(&Permission::View) {
                                let _ = reply.send(Err(Error::PermissionDenied));
                                continue;
                            }
                            let request = if ready.negotiated.app_view_window_subscription {
                                wire::SubscribeDisplays {
                                    app_view_windows: Some(update),
                                    ..Default::default()
                                }
                            } else {
                                for &id in &update.window_ids {
                                    let key = (update.app_view_id, id);
                                    if update.subscribed {
                                        legacy_closed_windows.remove(&key);
                                    } else {
                                        legacy_closed_windows.entry(key).or_insert(None);
                                    }
                                }
                                // Throttle the stream before asking an old host to remove it.
                                self.refresh_legacy_closed_windows(&mut legacy_closed_windows, &hidden_video).await?;
                                let mut selected = self.selected.borrow().clone().unwrap_or_default();
                                if let Some(snapshot) = self.app_window_lists.borrow().get(&update.app_view_id) {
                                    for id in snapshot.windows.iter().filter_map(|window| {
                                        (window.parent_window_id.is_none() && update.window_ids.contains(&window.window_id))
                                            .then_some(window.stream_id).flatten()
                                    }) {
                                        if update.subscribed {
                                            if !selected.contains(&id) { selected.push(id); }
                                        } else {
                                            selected.retain(|&selected| selected != id);
                                        }
                                    }
                                }
                                self.set_selected(selected.clone());
                                self.refresh_legacy_closed_windows(&mut legacy_closed_windows, &hidden_video).await?;
                                wire::SubscribeDisplays { display_ids: selected, ..Default::default() }
                            };
                            sender.send(message(Payload::SubscribeDisplays(request))).await?;
                            let _ = reply.send(Ok(()));
                        }
                        Some(Command::VirtualDisplay(action, reply)) => {
                            virtual_requests.retain(|_, reply| !reply.is_closed());
                            if virtual_requests.len() >= 4 {
                                let _ = reply.send(Err(Error::QueueFull));
                                continue;
                            }
                            if matches!(action, VirtualDisplayAction::Remove(0)) {
                                let _ = reply.send(Err(Error::VirtualDisplay(wire::VirtualDisplayStatus::NotFound)));
                                continue;
                            }
                            virtual_nonce += 1;
                            let payload = match action {
                                VirtualDisplayAction::Add(width, height) => Payload::AddVirtualDisplay(wire::AddVirtualDisplay { request_id: virtual_nonce, width, height }),
                                VirtualDisplayAction::Remove(display_id) => Payload::RemoveVirtualDisplay(wire::RemoveVirtualDisplay { request_id: virtual_nonce, display_id }),
                            };
                            sender.send(message(payload)).await?;
                            virtual_requests.insert(virtual_nonce, reply);
                        }
                        Some(Command::MatchWindow(action, size, reply)) => {
                            match_requests.retain(|_, reply| !reply.is_closed());
                            if match_requests.len() >= 4 {
                                let _ = reply.send(Err(Error::QueueFull));
                                continue;
                            }
                            match_nonce += 1;
                            match_action = action;
                            match_answered = false;
                            for selection in selection_after_match.drain(..) {
                                if let Command::Select(_, reply) | Command::Subscribe(_, reply) = selection {
                                    let _ = reply.send(Ok(()));
                                }
                            }
                            if action != wire::MatchWindowAction::End {
                                self.match_window.send_if_modified(|state| {
                                    std::mem::replace(&mut state.restored_locally, false)
                                });
                            }
                            sender.send(message(Payload::MatchWindowRequest(wire::MatchWindowRequest {
                                request_id: match_nonce, action: action as i32, size,
                            }))).await?;
                            match_requests.insert(match_nonce, reply);
                        }
                        Some(Command::AppView(mut request, reply)) => {
                            let action = request.action();
                            let app_input = core::is_app_view_input(&request);
                            if !app_input_controls && app_input {
                                let _ = reply.send(if action == wire::AppViewAction::FocusDisplay {
                                    app_focus = Some(request.display_id);
                                    Ok(wire::AppViewResult::default())
                                } else {
                                    Err(Error::AppView(wire::AppViewStatus::Unsupported))
                                });
                                continue;
                            }
                            if app_requests.len() >= 4 {
                                let _ = reply.send(Err(Error::QueueFull));
                                continue;
                            }
                            app_nonce += 1;
                            request.request_id = app_nonce;
                            request.input_controls = true;
                            if action == wire::AppViewAction::FocusDisplay && app_focus != Some(request.display_id) {
                                self.keyboard.release_all();
                                app_focus = Some(request.display_id);
                            }
                            let stream = if app_input { input.as_ref().map_or(&sender, |(stream, _)| stream) } else { &sender };
                            let payload = if app_view_multi && !app_input {
                                Payload::AppViewMultiRequest(request)
                            } else {
                                Payload::AppViewRequest(request)
                            };
                            stream.send(message(payload)).await?;
                            app_requests.insert(app_nonce, (action, reply));
                        }
                        Some(Command::Quality(change, reply)) => {
                            let result = self.apply_quality(&sender, &mut ordinary_quality, change).await;
                            let _ = reply.send(result.map(|request| requested_quality = request));
                        }
                        Some(Command::PauseVideo(paused, reply)) => {
                            let result = self.pause_video(&sender, requested_quality, paused).await;
                            let _ = reply.send(result);
                        }
                        Some(Command::PreferVideoCodec(preference, reply)) => {
                            let result = async {
                                if !self.grants.borrow().contains(&Permission::View) {
                                    return Err(Error::PermissionDenied);
                                }
                                let outcome = if supports_video_codec_switch {
                                    self.send_video_codec_preference(&sender, preference).await?;
                                    VideoCodecSwitchResult::Sent
                                } else {
                                    VideoCodecSwitchResult::NextConnection
                                };
                                self.preferred_video_codec.send_replace(preference);
                                Ok(outcome)
                            }.await;
                            let _ = reply.send(result);
                        }
                        Some(Command::Close(reason)) => {
                            if self.session.close_if_reconnecting(reason) { return Ok(()); }
                            if self.session.migration_status().is_some() && let Some((input, _)) = &input {
                                // The empty Input envelope is an ordered barrier
                                // in native recovery mode. The host acknowledges
                                // it only after earlier input has been applied.
                                let barrier = async {
                                    input.send_wait(wire::SessionMessage { payload: None }).await?;
                                    loop {
                                        match self.session.recv_control().await?.payload {
                                            Some(Payload::Pong(pong)) if pong.timestamp_us == super::INPUT_BARRIER => return Ok::<_, Error>(()),
                                            Some(Payload::Close(_)) => return Ok(()),
                                            None | Some(Payload::Pong(_) | Payload::DisplayList(_) | Payload::Permissions(_) | Payload::HostInputStatus(_) | Payload::InputSourceStatus(_) | Payload::WorkspaceTargetUpdate(_) | Payload::WindowsSessionStatus(_) | Payload::WindowsSessionList(_) | Payload::WindowsSessionResult(_) | Payload::VirtualDisplayResult(_) | Payload::MatchWindowResult(_) | Payload::AppViewResult(_) | Payload::AppViewMultiResult(_) | Payload::DisplayStreamFailure(_)) => {},
                                            _ => return Err(Error::Protocol("unexpected input barrier response")),
                                        }
                                    }
                                };
                                tokio::time::timeout(Duration::from_secs(2), barrier).await.map_err(|_| Error::Timeout)??;
                            }
                            self.session.close(reason).await?; return Ok(());
                        }
                        None => commands_open = false,
                    }
                }
                Some(event) = inbound.recv() => {
                    match event {
                        Inbound::Frame(delivery) => {
                            let video::FrameArrival { channel, codec, frame, workspace_input_id, totals } = delivery.take();
                            let generation = frame.path_generation;
                            if !desktop_active || migration.as_ref().is_some_and(|status| status.borrow().generation != generation) { continue; }
                            if hidden_video.borrow().contains(&frame.display_id) { continue; }
                            if self.video_codecs.current(frame.display_id) != Some(codec) { continue; }
                            #[cfg(feature = "workspace")]
                            let window_frame = workspace && frame.display_id == super::features::workspace::VIDEO_ID;
                            #[cfg(not(feature = "workspace"))]
                            let window_frame = false;
                            if window_frame != (workspace_input_id != 0) {
                                return Err(Error::Protocol("unexpected workspace video"));
                            }
                            if !window_frame && !self.displays.borrow().as_ref().is_some_and(|list| list.displays.iter().any(|display| display.id == frame.display_id)) {
                                if changing_displays { continue; }
                                return Err(Error::Protocol("video for unknown display"));
                            }
                            if multi_display && !window_frame && !self.selected.borrow().as_ref().is_some_and(|ids| ids.contains(&frame.display_id)) { continue; }
                            if !window_frame && let Some(display) = self.match_window.borrow().display {
                                let matched_frame = frame.display_id == display.id;
                                if (matched_frame && (frame.width, frame.height) != (display.width, display.height))
                                    || (!multi_match && !matched_frame) { continue; }
                            }
                            if let Some(previous) = display_streams.insert(frame.display_id, channel) && previous != channel {
                                return Err(Error::Protocol("multiple video streams for one display"));
                            }
                            #[cfg(feature = "workspace")]
                            let Some(frame) = window_video.frame(workspace_input_id, frame) else { continue; };
                            if self.grants.borrow().contains(&Permission::View) {
                                let previous = display_codecs.insert(frame.display_id, codec).or(ready.negotiated.codec);
                                if multi_display && previous != Some(codec) {
                                    let _ = self.session.events.send(SessionEvent::DisplayCodecChanged { display_id: frame.display_id, codec });
                                }
                                if (!multi_display || window_frame
                                    || self.selected.borrow().as_ref().and_then(|ids| ids.first()) == Some(&frame.display_id))
                                    && stats.codec.replace(codec) != Some(codec)
                                {
                                    self.stats.send_modify(|stats| stats.codec = Some(codec));
                                    let _ = self.session.events.send(SessionEvent::VideoCodecChanged(codec));
                                }
                                stats.decoded_frames += totals.frames; count += totals.frames; bytes += totals.bytes; decode_us += totals.decode_us;
                                let display_id = frame.display_id;
                                if is_window_display(self.displays.borrow().as_ref(), display_id) {
                                    *display_counts.entry(display_id).or_default() += totals.frames;
                                    #[cfg(target_os = "windows")]
                                    if super::window_pixel_trace::enabled()
                                        && !self.display_frames.borrow().contains_key(&display_id)
                                    {
                                        let frame = frame.clone();
                                        tokio::task::spawn_blocking(move || super::window_pixel_trace::decoder_output(&frame, codec));
                                    }
                                }
                                if let Some(frame) = stage_frames.admit(frame) {
                                    self.present_display_frame(frame, multi_display).await;
                                }
                            }
                        }
                        Inbound::DecodeFailed(display_id) if !hidden_video.borrow().contains(&display_id) => self.display_failed(wire::DisplayStreamFailure {
                            display_id, status: wire::DisplayStreamStatus::DecodeFailed as i32,
                        }),
                        Inbound::DecodeFailed(_) => {},
                        Inbound::Dropped => stats.dropped_frames += 1,
                        Inbound::Cursor(channel,payload) => {
                            match active_cursor {Some(active) if active != channel => return Err(Error::Protocol("multiple cursor streams")),None=>active_cursor=Some(channel),_=>{}}
                            if desktop_active && self.grants.borrow().contains(&Permission::View) { self.cursor_event(*payload)?; }
                        }
                        Inbound::CursorEnded => cursor_candidates -= 1,
                        Inbound::Error(_) if self.session.end() != SessionEnd::Open => return Ok(()),
                        Inbound::Error(error) => return Err(error),
                        Inbound::VideoEnded(channel) => {
                            video_workers.remove(&channel);
                            display_streams.retain(|_, previous| *previous != channel);
                        },
                    }
                }
                _ = tick.tick() => {
                    if migration.as_ref().is_none_or(|status| status.borrow().connected) {
                        let selection = self.selected.borrow().clone();
                        for display_id in self.video_codecs.check_timeouts(|id| {
                            !hidden_video.borrow().contains(&id) && (!multi_display && !supports_video_codec_switch || id >= 1 << 40
                                || selection.as_ref().map_or(!multi_display, |ids| ids.contains(&id)))
                        })? {
                            self.display_failed(wire::DisplayStreamFailure {
                                display_id, status: wire::DisplayStreamStatus::DecodeFailed as i32,
                            });
                        }
                    }
                    #[cfg(feature = "recording")]
                    self.recording.checkpoint()?;
                    let elapsed = sampled.elapsed().as_secs_f64().max(0.001);
                    stats.fps = count as f64 / elapsed;
                    stats.display_frame_sizes = self.display_frames.borrow().iter().map(|(&id, frame)| {
                        (id, (frame.width, frame.height))
                    }).collect();
                    let display_elapsed = displays_sampled.elapsed().as_secs_f64();
                    if display_elapsed >= 0.95 {
                        let frames = self.display_frames.borrow();
                        stats.display_fps.retain(|id, fps| {
                            *fps = display_counts.remove(id).unwrap_or_default() as f64 / display_elapsed;
                            frames.contains_key(id)
                        });
                        stats.display_fps.extend(display_counts.drain().filter_map(|(id, count)| {
                            frames.contains_key(&id).then_some((id, count as f64 / display_elapsed))
                        }));
                        displays_sampled = Instant::now();
                    }
                    stats.bitrate_bps = (bytes as f64 * 8.0 / elapsed) as u64;
                    stats.mean_decode_time = Duration::from_micros((decode_us / u128::from(count.max(1))).min(u128::from(u64::MAX)) as u64);
                    let fresh = take_rtt(rtt, video_generation);
                    if let Some(rtt) = fresh { stats.rtt = rtt; }
                    let game = *self.game_mode.borrow();
                    if game.supported && !game.suggested && game_suggestion.observe(
                        Instant::now(), direct_path && self.grants.borrow().contains(&Permission::View), video_generation, fresh,
                    ) {
                        self.game_mode.send_modify(|game| game.suggested = true);
                    }
                    self.stats.send_replace(stats.clone());
                    count = 0; bytes = 0; decode_us = 0; sampled = Instant::now();
                }
                _ = end.changed() => return Ok(()),
            }
        }
    }

    fn update_windows(&self, change: impl FnOnce(&mut WindowsSessions)) {
        if let Some(windows) = &self.windows_sessions {
            let mut state = windows.borrow().clone();
            change(&mut state);
            windows.send_replace(state.clone());
            let _ = self
                .session
                .events
                .send(SessionEvent::WindowsSessions(state));
        }
    }

    async fn send_video_codec_preference(
        &self,
        sender: &MessageSender,
        preference: Option<wire::Codec>,
    ) -> Result<()> {
        let ready = self.session.ready().expect("authenticated constructor");
        let codec = if let Some(codec) = preference {
            codec
        } else {
            let automatic = super::media::default_video_codec(
                super::media::local_platform(),
                &ready.video_codecs,
            )
            .ok_or(Error::Unavailable)?;
            if Some(automatic) == ready.negotiated.codec {
                wire::Codec::Unspecified
            } else {
                // Restore automatic selection even when Hello was ordered manually.
                sender
                    .send(video_codec_preference(wire::Codec::Unspecified))
                    .await?;
                automatic
            }
        };
        sender.send_wait(video_codec_preference(codec)).await
    }

    async fn apply_quality(
        &mut self,
        sender: &MessageSender,
        ordinary: &mut wire::QualityRequest,
        change: QualityChange,
    ) -> Result<wire::QualityRequest> {
        if !self.grants.borrow().contains(&Permission::View) {
            return Err(Error::PermissionDenied);
        }
        let state = *self.game_mode.borrow();
        let request = match change {
            QualityChange::Request(request) => request,
            QualityChange::GameMode { enabled: false, .. } if !state.enabled => {
                return Ok(*ordinary);
            }
            QualityChange::GameMode { enabled: false, .. } => *ordinary,
            QualityChange::GameMode { enabled: true, fps } => {
                let selection = self.selected.borrow();
                let list = self.displays.borrow();
                let display = list
                    .as_ref()
                    .and_then(|list| game_display(list, selection.as_deref()))
                    .ok_or(Error::Unavailable)?;
                wire::QualityRequest {
                    preset: wire::QualityPreset::Balanced as i32,
                    target_fps: fps,
                    max_bitrate_bps: u64::from(game_mode_bitrate_kbps(
                        display.width,
                        display.height,
                    )) * 1000,
                    automatic: true,
                    game_mode: true,
                }
            }
        };
        let second_screen = self
            .session
            .ready()
            .is_some_and(SessionReady::is_second_screen);
        let (fps, bitrate) = validate_quality(&request, state.supported, second_screen)?;
        sender
            .send(message(Payload::QualityRequest(request)))
            .await?;
        if request.game_mode != state.enabled {
            let ready = self.session.ready().expect("authenticated constructor");
            if request.game_mode {
                if !ready.supports_video_codec_switch() {
                    tracing::info!(
                        "game mode keeps the current video codec because switching was not negotiated"
                    );
                } else if let Some(codec) = super::media::game_video_codec(&ready.video_codecs) {
                    let saved = *self.preferred_video_codec.borrow();
                    self.send_video_codec_preference(sender, Some(codec))
                        .await?;
                    self.codec_before_game = Some(saved);
                }
            } else if let Some(saved) = self.codec_before_game {
                let codec = saved.filter(|codec| ready.video_codecs.contains(codec));
                self.send_video_codec_preference(sender, codec).await?;
                self.preferred_video_codec.send_replace(saved);
                self.codec_before_game = None;
            }
        }
        if !request.game_mode {
            *ordinary = request;
        }
        self.game_mode.send_if_modified(|game| {
            let new = if request.game_mode {
                GameModeStatus {
                    enabled: true,
                    target_fps: fps,
                    max_bitrate_kbps: (bitrate / 1000) as u32,
                    ..*game
                }
            } else {
                GameModeStatus {
                    enabled: false,
                    target_fps: 0,
                    max_bitrate_kbps: 0,
                    ..*game
                }
            };
            if *game == new {
                return false;
            }
            *game = new;
            true
        });
        Ok(request)
    }

    async fn pause_video(
        &self,
        sender: &MessageSender,
        quality: wire::QualityRequest,
        paused: bool,
    ) -> Result<()> {
        let ready = self.session.ready().expect("authenticated constructor");
        if ready.negotiated.video_pause {
            return sender
                .send(message(Payload::PauseVideo(wire::PauseVideo { paused })))
                .await;
        }
        let quality = if paused {
            wire::QualityRequest {
                preset: wire::QualityPreset::Low as i32,
                target_fps: 1,
                ..Default::default()
            }
        } else {
            quality
        };
        sender
            .send(message(Payload::QualityRequest(quality)))
            .await?;
        if !paused {
            let selected = self.selected.borrow().clone();
            for display_id in selected.into_iter().flatten() {
                sender
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            }
        }
        Ok(())
    }

    async fn present_display_frame(&mut self, frame: Arc<PresentationFrame>, multi_display: bool) {
        if !self.grants.borrow().contains(&Permission::View) {
            return;
        }
        let display_id = frame.display_id;
        if self.decoded_frames.receiver_count() > 0
            && let Some(cpu) = frame.clone().cpu_async().await
        {
            let _ = self.decoded_frames.send(cpu);
        }
        self.display_frames.send_modify(|frames| {
            if !multi_display {
                frames.clear();
            }
            frames.insert(display_id, frame.clone());
        });
        self.frames.send_replace(Some(frame));
        if self.failed_displays.remove(&display_id) {
            let _ = self
                .session
                .events
                .send(SessionEvent::DisplayStreamRecovered { display_id });
        }
    }

    fn set_selected(&self, ids: Vec<u64>) {
        self.frames.send_if_modified(|frame| {
            if frame
                .as_ref()
                .is_some_and(|frame| frame.display_id < 1 << 40 && !ids.contains(&frame.display_id))
            {
                *frame = None;
                return true;
            }
            false
        });
        self.display_frames
            .send_modify(|frames| frames.retain(|id, _| *id >= 1 << 40 || ids.contains(id)));
        self.selected.send_replace(Some(ids));
    }

    fn update_match_window(
        &self,
        result: &wire::MatchWindowResult,
        multi_match: bool,
        restored_locally: bool,
    ) -> Result<Result<Option<wire::MatchedDisplay>>> {
        let status = result.status();
        if status == wire::VirtualDisplayStatus::Unspecified {
            return Err(Error::Protocol("invalid window match result"));
        }
        if status == wire::VirtualDisplayStatus::TakenOver
            && (result.request_id != 0
                || result.display.is_some()
                || result.taken_over_by_participant_id.is_none_or(|id| id == 0))
        {
            return Err(Error::Protocol("invalid window match takeover notice"));
        }
        let inventory = self.displays.borrow();
        let contains = |id, size: Option<(u32, u32)>| {
            inventory.as_ref().is_some_and(|list| {
                list.displays.iter().any(|display| {
                    display.id == id
                        && size.is_none_or(|size| {
                            display.is_virtual && (display.width, display.height) == size
                        })
                })
            })
        };
        if let Some(display) = result.display
            && !contains(display.display_id, Some((display.width, display.height)))
        {
            return Err(Error::Protocol("invalid matched display"));
        }
        let display = result.display.map(Into::into);
        if let Some(subscription) = &result.subscription {
            let ids = &subscription.display_ids;
            if !super::media::valid_display_subscription(ids, |id| {
                is_window_display(inventory.as_ref(), id)
            }) || !ids.iter().all(|&id| contains(id, None))
                || !multi_match
                    && result
                        .display
                        .is_some_and(|display| ids.as_slice() != [display.display_id])
            {
                return Err(Error::Protocol("invalid window match subscription"));
            }
            let previous = self.match_window.borrow().display;
            if let Some(previous) = previous
                && (!multi_match || Some(previous) != display)
            {
                self.display_frames.send_modify(|frames| {
                    frames.remove(&previous.id);
                });
            }
            let current = self.selected.borrow().clone().unwrap_or_default();
            let previous_primary = current.first().copied();
            let selected = if multi_match
                && result.request_id == 0
                && display.is_none()
                && let Some(previous) = previous
                && self.grants.borrow().contains(&Permission::View)
            {
                // An explicit selection can cross the host's end notification.
                let retained: Vec<_> = current
                    .iter()
                    .copied()
                    .filter(|&id| id != previous.id && contains(id, None))
                    .collect();
                if retained.is_empty() && restored_locally {
                    ids.clone()
                } else {
                    retained
                }
            } else {
                ids.clone()
            };
            if !multi_match
                || previous_primary != selected.first().copied()
                || previous.is_some_and(|previous| {
                    Some(previous.id) == previous_primary && Some(previous) != display
                })
            {
                self.frames.send_replace(None);
            }
            self.set_selected(selected);
        }
        let failure = (status != wire::VirtualDisplayStatus::Success).then_some(status);
        self.match_window.send_if_modified(|state| {
            let mut next = MatchWindowState {
                display,
                failure,
                ..*state
            };
            if status == wire::VirtualDisplayStatus::TakenOver {
                next.taken_over_by_participant_id = result.taken_over_by_participant_id;
                next.restored_locally = false;
            } else if status == wire::VirtualDisplayStatus::Success && display.is_some() {
                next.taken_over_by_participant_id = None;
                next.restored_locally = false;
            } else if restored_locally {
                next.restored_locally = true;
            }
            if status == wire::VirtualDisplayStatus::Occupied
                && let Some(id) = result.occupant_participant_id.filter(|&id| id != 0)
            {
                next.availability = status;
                next.occupant_participant_id = Some(id);
            }
            if *state == next {
                return false;
            }
            *state = next;
            true
        });
        Ok(match failure {
            Some(wire::VirtualDisplayStatus::ControlRequired) => Err(Error::ControlRequired),
            Some(status) => Err(Error::VirtualDisplay(status)),
            None => Ok(result.display),
        })
    }

    fn display_failed(&mut self, failure: wire::DisplayStreamFailure) {
        let display_id = failure.display_id;
        let kind = self.displays.borrow().as_ref().and_then(|list| {
            list.displays
                .iter()
                .find(|display| display.id == display_id)
                .map(wire::Display::kind)
        });
        if display_id == 1 << 40 || kind.is_some() {
            self.failed_displays.insert(display_id);
        }
        // App windows keep their last picture until a replacement arrives or the stream leaves
        // the subscription. A stage frame also owns the crops for its particular layout.
        if !matches!(
            kind,
            Some(wire::DisplayKind::AppView | wire::DisplayKind::AppViewWindow)
        ) {
            self.display_frames
                .send_if_modified(|frames| frames.remove(&display_id).is_some());
        }
        let _ = self
            .session
            .events
            .send(SessionEvent::DisplayStreamFailed(failure));
    }

    fn cursor_event(&mut self, payload: Payload) -> Result<()> {
        let event = match payload {
            Payload::CursorShape(shape) => {
                let count = u64::from(shape.width) * u64::from(shape.height);
                if shape.width == 0
                    || shape.height == 0
                    || shape.width > 1024
                    || shape.height > 1024
                    || count * 4 != shape.rgba.len() as u64
                    || shape.hotspot_x >= shape.width
                    || shape.hotspot_y >= shape.height
                    || (!shape.xor_mask.is_empty() && shape.xor_mask.len() as u64 != count)
                {
                    return Err(Error::Protocol("invalid cursor bitmap"));
                }
                self.cursor
                    .send_modify(|cursor| cursor.shape = Some(shape.clone()));
                SessionEvent::CursorShape(shape)
            }
            Payload::CursorPosition(mut position) => {
                self.pending_cursor = None;
                let inventory = self.displays.borrow();
                let Some(display) = inventory.as_ref().and_then(|list| {
                    list.displays
                        .iter()
                        .find(|display| display.id == position.display_id)
                }) else {
                    // The cursor stream and display inventory can arrive in either order.
                    if self.cursor_follow {
                        self.pending_cursor = Some(position);
                    }
                    return Ok(());
                };
                if position.x < 0 || position.y < 0 {
                    return Err(Error::Protocol("cursor position outside display"));
                }
                if position.x as u32 >= display.width || position.y as u32 >= display.height {
                    if !self.cursor_follow {
                        return Err(Error::Protocol("cursor position outside display"));
                    }
                    self.pending_cursor = Some(position);
                    return Ok(());
                }
                position.external_move &= self.cursor_follow;
                self.cursor
                    .send_modify(|cursor| cursor.position = Some(position));
                SessionEvent::CursorPosition(position)
            }
            Payload::CursorHidden(_) => {
                self.pending_cursor = None;
                self.cursor.send_modify(|cursor| cursor.position = None);
                SessionEvent::CursorHidden
            }
            _ => return Err(Error::Protocol("unexpected cursor payload")),
        };
        let _ = self.session.events.send(event);
        Ok(())
    }
}

fn video_codec_preference(codec: wire::Codec) -> wire::SessionMessage {
    message(Payload::VideoFeedback(wire::VideoFeedback {
        preferred_codec: Some(codec as i32),
        ..Default::default()
    }))
}

fn primary_display(list: &wire::DisplayList) -> u64 {
    list.displays
        .iter()
        .find(|display| display.primary)
        .or(list.displays.first())
        .expect("validated display inventory")
        .id
}

fn is_window_display(list: Option<&wire::DisplayList>, id: u64) -> bool {
    list.is_some_and(|list| {
        list.displays
            .iter()
            .any(|display| display.id == id && display.kind() == wire::DisplayKind::AppViewWindow)
    })
}

fn validate_displays(list: &wire::DisplayList, seamless: bool) -> Result<()> {
    let windows = list
        .displays
        .iter()
        .filter(|display| display.kind() == wire::DisplayKind::AppViewWindow)
        .count();
    if list.displays.is_empty()
        || list.displays.len() - windows > 16
        || windows > super::media::MAX_APP_VIEW_STREAMS
        || windows != 0 && !seamless
    {
        return Err(Error::Protocol("invalid display inventory"));
    }
    for (index, display) in list.displays.iter().enumerate() {
        if display.width == 0
            || display.height == 0
            || display.width > 16383
            || display.height > 16383
            || u64::from(display.width) * u64::from(display.height) > 33_554_432
            || display.name.len() > 1024
            || !display.scale.is_finite()
            || display.scale <= 0.0
            || display.logical_x.is_some() != display.logical_y.is_some()
            || display.logical_x.is_some_and(|x| !x.is_finite())
            || display.logical_y.is_some_and(|y| !y.is_finite())
            || list.displays[..index]
                .iter()
                .any(|previous| previous.id == display.id)
        {
            return Err(Error::Protocol("invalid display inventory"));
        }
    }
    Ok(())
}
