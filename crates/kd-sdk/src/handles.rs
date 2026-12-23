use std::{sync::Arc, time::Duration};

use crate::{
    DisplayList, Error, HostEvent, InputEvent, PeerInfo, Permission, QualityRequest, Result,
    SessionPath, Statistics,
};

/// Latest decoded frame for an individual remote display.
pub struct DisplayFrameReceiver(kd_core::DisplayFrameReceiver);

impl DisplayFrameReceiver {
    /// Reads the most recently decoded frame while this display is subscribed.
    pub fn latest(&self) -> Option<Arc<VideoFrame>> {
        self.0.latest().map(video_frame)
    }

    /// Waits for the next distinct frame or session shutdown.
    pub async fn recv(&mut self) -> Option<Arc<VideoFrame>> {
        self.0.recv().await.map(video_frame)
    }
}

/// Bounded diagnostic subscription to individual decoded video frames.
#[cfg(feature = "unstable-internal")]
pub struct DecodedVideoFrames(tokio::sync::broadcast::Receiver<Arc<kd_core::VideoFrame>>);

#[cfg(feature = "unstable-internal")]
impl DecodedVideoFrames {
    /// Receives the next frame, reporting any diagnostic subscriber overrun.
    pub async fn recv(
        &mut self,
    ) -> std::result::Result<Arc<VideoFrame>, tokio::sync::broadcast::error::RecvError> {
        self.0.recv().await.map(video_frame)
    }
}

/// Latest decoded frame from any subscribed remote display.
#[cfg(feature = "unstable-internal")]
pub struct FrameReceiver(kd_core::internal::kd_session::runtime::FrameReceiver);

#[cfg(feature = "unstable-internal")]
impl FrameReceiver {
    /// Waits for the next frame or session shutdown.
    pub async fn recv(&mut self) -> Option<Arc<VideoFrame>> {
        self.0.recv().await.map(video_frame)
    }
}

fn video_frame(source: Arc<kd_core::VideoFrame>) -> Arc<VideoFrame> {
    Arc::new(VideoFrame {
        display_id: source.display_id,
        width: source.pixels.width,
        height: source.pixels.height,
        pts_us: source.pixels.pts,
        decode_time: source.decode_time,
        source,
    })
}

/// A running host with event-driven approval and password management.
pub struct HostHandle {
    pub(crate) inner: kd_core::HostHandle,
}
impl HostHandle {
    /// Lists collaboration rooms and applies local control actions.
    pub fn collaboration(&self) -> crate::HostCollaborationHandle {
        self.inner.collaboration()
    }

    /// Desktop role-switch operations for incoming sessions.
    #[cfg(feature = "unstable-internal")]
    pub fn switch_responder(&self) -> kd_core::SwitchResponder {
        self.inner.switch_responder()
    }
    /// Local reverse authorizations for an explicitly initiated switch.
    #[cfg(feature = "unstable-internal")]
    pub fn switch_issuer(&self) -> kd_core::LocalSwitchIssuer {
        self.inner.switch_issuer()
    }
    /// Current host settings and administrator metadata.
    pub fn host_security(&self) -> crate::HostSecuritySettings {
        self.inner.host_security()
    }
    /// Persists and applies host preferences.
    pub fn set_host_security(&self, settings: crate::HostSecuritySettings) -> Result<()> {
        Ok(self.inner.set_host_security(settings)?)
    }
    /// Whether a settings PIN exists.
    pub fn has_settings_pin(&self) -> bool {
        self.inner.has_settings_pin()
    }
    /// Whether settings currently need authorization.
    pub fn settings_locked(&self) -> bool {
        self.inner.settings_locked()
    }
    /// Current PIN authorization and its deadline in the hosting process.
    pub fn settings_lock_state(&self) -> crate::SettingsLockState {
        self.inner.settings_lock_state()
    }
    /// Authorizes settings for five minutes.
    pub fn unlock_settings(&self, pin: &str) -> Result<()> {
        Ok(self.inner.unlock_settings(pin)?)
    }
    /// Ends temporary settings authorization.
    pub fn lock_settings(&self) {
        self.inner.lock_settings();
    }
    /// Stores or clears the local PIN verifier.
    pub fn set_settings_pin(&self, pin: Option<&str>) -> Result<()> {
        Ok(self.inner.set_settings_pin(pin)?)
    }
    /// Checks authorization before a protected application operation.
    pub fn require_settings_unlocked(&self) -> Result<()> {
        Ok(self.inner.require_settings_unlocked()?)
    }
    /// Changes the registered host identifier.
    pub async fn set_device_id(&self, id: &str) -> Result<String> {
        Ok(self.inner.set_device_id(id).await?)
    }
    /// Saves and applies a local incoming connection preference.
    pub fn set_approval_mode(&self, mode: crate::ApprovalMode) -> Result<()> {
        Ok(self.inner.set_approval_mode(mode)?)
    }
    /// Closes all current incoming sessions.
    pub fn disconnect_all(&self) {
        self.inner.disconnect_all();
    }
    /// Queues removal of the named incoming session's virtual display.
    pub fn remove_virtual_display(&self, session_id: &str, display_id: u64) -> bool {
        self.inner.remove_virtual_display(session_id, display_id)
    }
    /// Queues restoration of the named incoming session's window match.
    pub fn end_match_window(&self, session_id: &str) -> bool {
        self.inner.end_match_window(session_id)
    }

    /// Ends the incoming session's remote application from the host panel.
    pub fn end_app_view(&self, session_id: &str) -> bool {
        self.inner.end_app_view(session_id)
    }
    /// Subscribes to host events independently from commands.
    pub fn subscribe(&self) -> tokio::sync::broadcast::Receiver<HostEvent> {
        self.inner.subscribe()
    }
    /// Returns the current allowed subset for an unexpired approval.
    pub fn approval_permissions(&self, id: u64) -> Option<Vec<Permission>> {
        self.inner.approval_permissions(id)
    }
    /// Feature controls for an active incoming session.
    pub fn features(&self, id: &str) -> Option<crate::FeatureHandle> {
        self.inner.features(id)
    }
    /// Per-open consent and stop controls for a hosted camera session.
    #[cfg(feature = "screen")]
    pub fn camera(&self, id: &str) -> Option<crate::CameraHandle> {
        self.features(id)?.camera()
    }

    /// Agent indicators and local consent requests, separate from desktop events.
    #[cfg(feature = "agent")]
    pub fn agent_events(&self) -> tokio::sync::broadcast::Receiver<crate::AgentEvent> {
        self.inner.agent_events()
    }
    /// Resolves one local human agent confirmation; expired IDs return false.
    #[cfg(feature = "agent")]
    pub fn confirm_agent_action(&self, id: u64, allow: bool) -> bool {
        self.inner.confirm_agent_action(id, allow)
    }
    /// Registered device ID, or None when serving offline.
    pub fn id(&self) -> Option<&str> {
        self.inner.id()
    }
    /// Watches the server registration and retry state of this host.
    #[cfg(feature = "unstable-internal")]
    pub fn server_status(
        &self,
    ) -> tokio::sync::watch::Receiver<crate::unstable_internal::HostServerStatus> {
        self.inner.server_status()
    }
    /// Receives lifecycle, approval and password-refresh events.
    pub async fn next_event(&mut self) -> Result<HostEvent> {
        self.inner.next_event().await.map_err(|error| match error {
            tokio::sync::broadcast::error::RecvError::Lagged(count) => Error::EventsLagged(count),
            tokio::sync::broadcast::error::RecvError::Closed => Error::Closed,
        })
    }
    /// Approves or refuses a pending request. False means the request expired.
    pub fn approve(&self, request_id: u64, allow: bool) -> bool {
        self.inner.approve(request_id, allow)
    }
    /// Approves the requested subset or rejects with None; expired requests return false.
    pub fn approve_permissions(&self, id: u64, grants: Option<Vec<Permission>>) -> bool {
        self.inner.approve_permissions(id, grants)
    }
    /// Authoritative fixed verifier state.
    pub fn has_fixed_password(&self) -> bool {
        self.inner.has_fixed_password()
    }
    /// Rotates the one-time password without stopping any sessions.
    pub fn refresh_one_time_password(&self) -> Result<String> {
        Ok(self.inner.refresh_one_time_password()?)
    }
    /// Selects the OTP length and immediately rotates it.
    pub fn set_one_time_password_length(&self, length: usize) -> Result<String> {
        Ok(self.inner.set_one_time_password_length(length)?)
    }
    /// Disconnects one real session ID; false means it is no longer active.
    pub fn disconnect_session(&self, id: &str) -> bool {
        self.inner.disconnect_session(id)
    }
    /// Sets or removes the persisted fixed password verifier.
    pub fn set_password(&self, password: Option<String>) -> Result<()> {
        Ok(self.inner.set_password(password)?)
    }
    /// Sends a message to one active host session.
    pub async fn send_chat(&self, session_id: &str, text: impl Into<String>) -> Result<()> {
        Ok(self.inner.send_chat(session_id, text).await?)
    }
    /// Accesses live chat groups, scoped by host desktop.
    pub fn group_chat(&self) -> crate::HostGroupChat {
        self.inner.group_chat()
    }
    /// Stops hosting through a shared command handle and awaits resource cleanup.
    pub async fn shutdown(&self) -> Result<()> {
        Ok(self.inner.shutdown().await?)
    }
    /// Replaces local grants for one active host session, within policy and request limits.
    pub fn set_session_permissions(&self, id: &str, permissions: Vec<Permission>) -> Result<()> {
        Ok(self.inner.set_session_permissions(id, permissions)?)
    }
    /// Current annotation state for an incoming session.
    pub fn annotation_status(&self, id: &str) -> Option<crate::AnnotationStatus> {
        self.inner.annotation_status(id)
    }
    /// Clears the host whiteboard for all controllers.
    pub fn clear_annotations(&self) -> Result<()> {
        Ok(self.inner.clear_annotations()?)
    }
    /// Clears the whiteboard and closes annotation for current controllers.
    pub fn close_annotations(&self) -> Result<()> {
        Ok(self.inner.close_annotations()?)
    }
    /// Reads current per-session grants.
    pub fn session_permissions(&self, id: &str) -> Result<Vec<Permission>> {
        Ok(self.inner.session_permissions(id)?)
    }
    /// Enables or withdraws public identity hints on the LAN.
    #[cfg(feature = "assist")]
    pub fn set_lan_discovery(&self, enabled: bool) -> Result<()> {
        Ok(self.inner.set_lan_discovery(enabled)?)
    }
    /// Changes LAN discovery without blocking the session executor.
    #[cfg(feature = "assist")]
    pub async fn set_lan_discovery_async(&self, enabled: bool) -> Result<()> {
        Ok(self.inner.set_lan_discovery_async(enabled).await?)
    }
    /// Closes active sessions and releases platform resources.
    pub async fn stop(&mut self) -> Result<()> {
        Ok(self.inner.stop().await?)
    }
    /// Pauses this host for installation, refusing while a session is in progress.
    pub async fn stop_if_idle(&mut self) -> Result<()> {
        Ok(self.inner.stop_if_idle().await?)
    }
}

/// Decoded frame handle; owned pixels remain alive while this handle is retained.
pub struct VideoFrame {
    /// Selected display ID.
    pub display_id: u64,
    /// Width in physical pixels.
    pub width: u32,
    /// Height in physical pixels.
    pub height: u32,
    /// Presentation timestamp in session-relative microseconds.
    pub pts_us: i64,
    /// Time spent decoding this frame.
    pub decode_time: Duration,
    source: Arc<kd_core::VideoFrame>,
}
impl VideoFrame {
    /// Layout code of a composite application frame, or zero for other video.
    pub fn layout_generation(&self) -> u64 {
        self.source.layout_generation
    }

    /// Local monotonic time at the end of the decode operation.
    pub fn decoded_at(&self) -> std::time::Instant {
        self.source.decoded_at
    }

    /// Encoded video payload size, without transport framing.
    pub fn encoded_bytes(&self) -> usize {
        self.source.encoded_bytes
    }

    /// Borrows the Y, U, V planes, without copying.
    pub fn i420_planes(&self) -> [&[u8]; 3] {
        let planes = &self.source.pixels.planes;
        [&planes[0], &planes[1], &planes[2]]
    }
    /// Returns the byte stride of each I420 plane.
    pub fn strides(&self) -> [usize; 3] {
        self.source.pixels.strides
    }
}

/// Converts one decoded frame to tightly packed BGRA8 for CPU presentation.
pub fn frame_bgra(frame: &VideoFrame) -> Result<Vec<u8>> {
    Ok(kd_core::frame_bgra(&frame.source)?)
}

/// An authenticated remote session, hiding transport and session drivers.
pub struct RemoteSession {
    pub(crate) inner: kd_core::RemoteSession,
    pub(crate) activity: std::sync::Mutex<Option<kd_core::SessionLease>>,
}

/// Cloneable access to the selected Windows desktop and its candidate inventory.
#[derive(Clone)]
pub struct WindowsSessionControl(kd_core::WindowsSessionControl);

impl WindowsSessionControl {
    /// Returns the existing state and follows subsequent changes.
    pub fn subscribe(&self) -> tokio::sync::watch::Receiver<crate::WindowsSessions> {
        self.0.subscribe()
    }

    /// Selects or switches to an observed candidate.
    pub async fn select(
        &self,
        candidate: &crate::WindowsSessionCandidate,
    ) -> Result<crate::WindowsSessionSelection> {
        Ok(self.0.select(candidate).await?)
    }
}

impl RemoteSession {
    /// Returns the negotiated controller collaboration interface.
    pub fn collaboration(&self) -> Option<crate::SessionCollaboration> {
        self.inner.collaboration()
    }

    /// Whether this connection wrote or updated a locally saved fixed password.
    pub fn password_saved(&self) -> bool {
        self.inner.password_saved()
    }

    /// Shares Windows desktop selection with another task, when supported.
    pub fn windows_session_control(&self) -> Option<WindowsSessionControl> {
        self.inner
            .windows_session_control()
            .map(WindowsSessionControl)
    }
    /// Candidate list and current desktop, including a pending selection or RDP disconnect.
    pub fn windows_sessions(&self) -> Option<tokio::sync::watch::Receiver<crate::WindowsSessions>> {
        self.inner.windows_sessions()
    }

    /// Selects or switches to this candidate using its authenticated login key.
    pub async fn select_windows_session(
        &self,
        candidate: &crate::WindowsSessionCandidate,
    ) -> Result<crate::WindowsSessionSelection> {
        Ok(self.inner.select_windows_session(candidate).await?)
    }

    /// Returns role-switch operations for a negotiated desktop session.
    #[cfg(feature = "unstable-internal")]
    pub fn switch_initiator(&self) -> Option<kd_core::SwitchInitiator> {
        self.inner.switch_initiator()
    }

    /// The remote host's negotiated Windows administrator mode.
    #[cfg(feature = "assist")]
    pub fn elevation_mode(&self) -> crate::ElevationMode {
        self.features().elevation_mode()
    }

    /// Requests local consent to start administrator mode on the remote host.
    #[cfg(feature = "assist")]
    pub async fn request_elevation(
        &self,
        progress: impl FnMut(crate::ElevationProgress),
    ) -> Result<crate::ElevationProgress> {
        Ok(self.features().request_elevation(progress).await?)
    }
    /// Latest link health from peer receive time and physical path recovery.
    pub fn link_status(&self) -> crate::LinkStatus {
        self.inner.link_status()
    }
    /// Actual input capability reported by an authenticated host.
    pub fn host_input_status(&self) -> crate::HostInputIssue {
        self.inner.host_input_status()
    }

    /// Whether the host's macOS login is locked, if reported.
    pub fn macos_screen_locked(&self) -> Option<bool> {
        self.inner.macos_screen_locked()
    }
    /// Stable reason after the remote host or transport ends a session.
    pub fn close_reason(&self) -> Option<&'static str> {
        self.inner.close_reason()
    }
    /// Display name of the controller that disconnected this session, if one did.
    pub fn disconnected_by(&self) -> Option<String> {
        self.inner.disconnected_by()
    }
    /// Whether the session ended because its connection was lost, and neither side closed it.
    /// `KubeDesk::reconnect_lost_session` can reopen such a session.
    pub fn connection_lost(&self) -> bool {
        self.inner.connection_lost()
    }
    /// Requests authenticated closure without mutably borrowing the event consumer.
    pub async fn request_close(&self) -> Result<()> {
        Ok(self.inner.request_close().await?)
    }

    /// Runs a structured method over the encrypted Agent channel.
    #[cfg(feature = "agent")]
    pub async fn agent_call(
        &self,
        method: &str,
        params: serde_json::Value,
    ) -> Result<crate::AgentReply> {
        Ok(self.inner.features().agent_call(method, params).await?)
    }
    /// Subscribes to cursor, display and grant updates.
    pub fn events(&self) -> tokio::sync::broadcast::Receiver<crate::SessionEvent> {
        self.inner.events()
    }
    /// Whether this controller and the device negotiated cursor echo suppression.
    pub fn cursor_follow(&self) -> bool {
        self.inner.cursor_follow()
    }
    /// Latest remote cursor, including updates from before subscribing to events.
    pub fn cursor_snapshot(&self) -> crate::CursorSnapshot {
        self.inner.cursor_snapshot()
    }
    /// Waits for termination and returns the authenticated close or disconnect diagnostic.
    pub async fn wait_closed(&self) -> String {
        let reason = self.inner.wait_closed().await;
        drop(self.activity.lock().expect("session lease poisoned").take());
        reason
    }
    /// Server-assigned identifier, or a shared local identifier for an offline connection.
    pub fn session_id(&self) -> &str {
        self.inner.session_id()
    }
    /// Cloneable feature controls and event subscription.
    pub fn features(&self) -> crate::FeatureHandle {
        self.inner.features()
    }
    /// Whiteboard negotiated for this controller session, with live authorization state.
    pub fn annotation(&self) -> Option<crate::AnnotationSender> {
        self.inner.features().annotation()
    }

    /// Reads shared ink even if this controller cannot draw.
    pub fn annotation_reader(&self) -> Option<crate::AnnotationReader> {
        self.inner.annotation_reader()
    }

    /// Group chat including sender metadata and the live join boundary.
    pub fn group_chat(&self) -> Option<crate::GroupChat> {
        self.inner.group_chat()
    }

    /// Camera inventory and viewing controls on a supporting peer.
    #[cfg(feature = "screen")]
    pub fn camera(&self) -> Option<crate::CameraHandle> {
        self.features().camera()
    }
    /// Window workspace negotiated for this remote session.
    #[cfg(feature = "workspace")]
    pub fn workspace(&self) -> Option<crate::Workspace> {
        self.inner.workspace()
    }
    /// Opens a file queue with a local filesystem root.
    pub async fn files(
        &self,
        local_root: impl Into<std::path::PathBuf>,
    ) -> Result<crate::FileTransfer> {
        self.inner
            .features()
            .files(local_root)
            .await
            .map_err(Error::from)
    }
    /// Enables or disables authorized bidirectional clipboard synchronization.
    pub async fn set_clipboard_enabled(&self, enabled: bool) -> Result<()> {
        self.inner
            .features()
            .set_clipboard_enabled(enabled)
            .await
            .map_err(Error::from)
    }
    /// Opens one remote PTY, using the user's default shell when shell is empty.
    pub async fn open_terminal(
        &self,
        shell: &str,
        rows: u32,
        columns: u32,
    ) -> Result<crate::Terminal> {
        self.inner
            .features()
            .open_terminal(shell, rows, columns)
            .await
            .map_err(Error::from)
    }
    /// Binds a loopback listener and forwards accepted connections to a remote destination.
    pub async fn open_port_forward(
        &self,
        local_port: u16,
        remote_host: impl Into<String>,
        remote_port: u16,
    ) -> Result<crate::PortForward> {
        self.inner
            .features()
            .open_port_forward(local_port, remote_host, remote_port)
            .await
            .map_err(Error::from)
    }
    /// Enables or disables authorized remote system audio.
    #[cfg(feature = "audio")]
    pub async fn set_audio_enabled(&self, enabled: bool) -> Result<()> {
        Ok(self.features().set_audio_enabled(enabled).await?)
    }
    /// Includes authorized remote audio in an active recording without playing it locally.
    #[cfg(all(feature = "audio", feature = "recording"))]
    pub async fn enable_recording_audio(&self) -> Result<()> {
        Ok(self.features().enable_recording_audio().await?)
    }
    /// Sets local playback gain from 0 through 1.
    #[cfg(feature = "audio")]
    pub fn set_audio_volume(&self, volume: f32) -> Result<()> {
        Ok(self.features().set_audio_volume(volume)?)
    }
    /// Locks, logs out or reboots the host after its current permission check.
    #[cfg(feature = "assist")]
    pub async fn power(&self, action: crate::PowerAction) -> Result<()> {
        Ok(self.features().power(action).await?)
    }
    /// Starts/stops a Windows capture-excluded black overlay.
    #[cfg(feature = "assist")]
    pub async fn set_privacy(&self, enabled: bool, block_input: bool) -> Result<()> {
        Ok(self.features().set_privacy(enabled, block_input).await?)
    }
    /// Starts optional local recording and returns the path with its container extension.
    #[cfg(feature = "recording")]
    pub async fn start_recording(
        &self,
        path: impl AsRef<std::path::Path>,
    ) -> Result<std::path::PathBuf> {
        Ok(self.inner.start_recording(path).await?)
    }
    /// Stops recording unless host policy requires it.
    #[cfg(feature = "recording")]
    pub fn stop_recording(&self) -> Result<()> {
        Ok(self.inner.stop_recording()?)
    }
    /// Whether received video packets are being saved locally.
    #[cfg(feature = "recording")]
    pub fn is_recording(&self) -> bool {
        self.inner.is_recording()
    }

    /// Destination of the current recording segment.
    #[cfg(feature = "recording")]
    pub fn recording_path(&self) -> Option<std::path::PathBuf> {
        self.inner.recording_path()
    }

    /// Paths of segments opened by the last recording, available after closing the session.
    #[cfg(feature = "recording")]
    pub fn recorded_paths(&self) -> Vec<std::path::PathBuf> {
        self.inner.recorded_paths()
    }
    /// Releases held input and switches local view-only behavior.
    pub async fn set_view_only(&self, enabled: bool) -> Result<()> {
        Ok(self.inner.set_view_only(enabled).await?)
    }
    /// Current Mac shortcut mapping preference.
    pub fn mac_shortcut_mapping(&self) -> bool {
        self.inner.mac_shortcut_mapping()
    }
    /// Releases held input and changes the Mac shortcut mapping preference.
    pub async fn set_mac_shortcut_mapping(&self, enabled: bool) -> Result<()> {
        Ok(self.inner.set_mac_shortcut_mapping(enabled).await?)
    }
    /// Where this session composes text.
    pub fn input_method_mode(&self) -> crate::InputMethodMode {
        self.inner.input_method_mode()
    }
    /// Changes where this session composes text.
    pub async fn set_input_method_mode(&self, mode: crate::InputMethodMode) -> Result<()> {
        Ok(self.inner.set_input_method_mode(mode).await?)
    }
    /// Observes the latest host keyboard input source.
    pub fn remote_input_source(&self) -> tokio::sync::watch::Receiver<Option<crate::InputSource>> {
        self.inner.remote_input_source()
    }
    /// Requests the next enabled host keyboard input source.
    pub async fn switch_remote_input_source(&self) -> Result<()> {
        Ok(self.inner.switch_remote_input_source().await?)
    }
    /// Current local input suppression switch.
    pub fn view_only(&self) -> bool {
        self.inner.view_only()
    }
    /// Proven peer identity, fingerprint and SAS.
    pub fn peer(&self) -> &PeerInfo {
        self.inner.peer()
    }
    /// Operating system reported in the peer's authenticated Hello.
    pub fn peer_platform(&self) -> crate::Platform {
        self.inner.peer_platform()
    }
    /// Final selected path.
    pub fn path(&self) -> &SessionPath {
        self.inner.path()
    }
    /// Receives the latest decoded frame, skipping overwritten older frames.
    pub async fn next_frame(&mut self) -> Option<Arc<VideoFrame>> {
        self.inner.next_frame().await.map(video_frame)
    }

    /// A latest-frame receiver independent of the session's other operations.
    #[cfg(feature = "unstable-internal")]
    pub fn frame_receiver(&self) -> FrameReceiver {
        FrameReceiver(self.inner.frame_receiver())
    }
    /// Returns the current authenticated display inventory.
    pub async fn displays(&self) -> Result<DisplayList> {
        Ok(self.inner.displays().await?)
    }
    /// Selects a remote display from the inventory.
    pub async fn select_display(&self, id: u64) -> Result<()> {
        Ok(self.inner.select_display(id).await?)
    }
    /// Video codecs offered by both endpoints.
    pub fn available_video_codecs(&self) -> &[crate::VideoCodec] {
        self.inner.available_video_codecs()
    }
    /// Current preference, with `None` selecting automatic negotiation.
    pub fn preferred_video_codec(&self) -> Option<crate::VideoCodec> {
        self.inner.preferred_video_codec()
    }
    /// Whether both endpoints negotiated in-session codec switching.
    pub fn supports_video_codec_switch(&self) -> bool {
        self.inner.supports_video_codec_switch()
    }
    /// Requests a session-wide codec change, or automatic selection with `None`.
    pub async fn set_preferred_video_codec(
        &self,
        codec: Option<crate::VideoCodec>,
    ) -> Result<crate::VideoCodecSwitchResult> {
        Ok(self.inner.set_preferred_video_codec(codec).await?)
    }
    /// Whether the connection can subscribe to multiple displays at once.
    pub fn supports_multiple_displays(&self) -> bool {
        self.inner.supports_multiple_displays()
    }
    /// Current eligibility to add a virtual display on this host.
    pub fn virtual_display_status(&self) -> crate::VirtualDisplayStatus {
        self.inner.virtual_display_status()
    }
    /// Ordered subscription, with the main display first.
    pub fn subscribed_displays(&self) -> Vec<u64> {
        self.inner.subscribed_displays()
    }
    /// Replaces the set of displays carrying video.
    pub async fn subscribe_displays(&self, ids: Vec<u64>) -> Result<()> {
        Ok(self.inner.subscribe_displays(ids).await?)
    }
    /// Observes decoded frames independently for one display.
    pub fn frames_for_display(&self, id: u64) -> DisplayFrameReceiver {
        DisplayFrameReceiver(self.inner.frames_for_display(id))
    }
    /// Observes individual decoded video frames for diagnostics.
    #[cfg(feature = "unstable-internal")]
    pub fn decoded_video_frames(&self) -> DecodedVideoFrames {
        DecodedVideoFrames(self.inner.decoded_video_frames())
    }
    /// Creates a virtual display and returns its session-local ID.
    pub async fn add_virtual_display(&self, width: u32, height: u32) -> Result<u64> {
        Ok(self.inner.add_virtual_display(width, height).await?)
    }
    /// Removes this session's virtual display.
    pub async fn remove_virtual_display(&self, id: u64) -> Result<()> {
        Ok(self.inner.remove_virtual_display(id).await?)
    }
    /// Observes current and future window matching state.
    pub fn match_window_changes(&self) -> tokio::sync::watch::Receiver<crate::MatchWindowState> {
        self.inner.match_window_changes()
    }
    /// Starts matching the controller viewport on a virtual display.
    pub async fn start_match_window(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::MatchedDisplay> {
        Ok(self.inner.start_match_window(size).await?)
    }
    /// Changes the size and HiDPI of the matched display.
    pub async fn resize_match_window(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::MatchedDisplay> {
        Ok(self.inner.resize_match_window(size).await?)
    }
    /// Ends the match and restores the host desktop.
    pub async fn end_match_window(&self) -> Result<()> {
        Ok(self.inner.end_match_window().await?)
    }

    /// Observes app view availability, its display and why it ended.
    pub fn app_view_changes(&self) -> tokio::sync::watch::Receiver<crate::AppViewState> {
        self.inner.app_view_changes()
    }

    /// Lists the host's applications and their IDs for this session.
    pub async fn list_app_view_apps(&self) -> Result<Vec<crate::WorkspaceApp>> {
        Ok(self.inner.list_app_view_apps().await?)
    }

    /// Lists the top-level windows of a catalog application.
    pub async fn list_app_view_choices(&self, app_id: u64) -> Result<crate::AppViewWindowCatalog> {
        Ok(self.inner.list_app_view_choices(app_id).await?)
    }

    /// Starts the view with an optional selection of windows.
    pub async fn start_app_view_selected(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
        seamless: bool,
        selection: Option<crate::AppViewWindowSelection>,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self
            .inner
            .start_app_view_selected(app_id, size, seamless, selection)
            .await?)
    }

    /// Opens existing windows or a new window in the active view.
    pub async fn open_app_view_windows(
        &self,
        app_view_id: u64,
        selection: crate::AppViewWindowSelection,
    ) -> Result<()> {
        Ok(self
            .inner
            .open_app_view_windows(app_view_id, selection)
            .await?)
    }

    /// Opens the selected catalog application and starts its display subscription.
    pub async fn start_app_view(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.start_app_view(app_id, size).await?)
    }

    /// Starts an application in seamless mode, with a single-display fallback.
    pub async fn start_app_view_windows(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.start_app_view_windows(app_id, size).await?)
    }

    /// Takes over the application slot and requests seamless mode.
    pub async fn take_over_app_view_windows(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.take_over_app_view_windows(app_id, size).await?)
    }

    /// Watches the active application window inventory and its stream IDs.
    pub fn app_view_windows_changes(
        &self,
    ) -> tokio::sync::watch::Receiver<Option<crate::AppViewWindows>> {
        self.inner.app_view_windows_changes()
    }
    /// Reports whether the controller's native app window is visible.
    pub async fn report_app_view_window_visibility(
        &self,
        window_id: u64,
        stream_id: u64,
        visible: bool,
    ) -> Result<()> {
        Ok(self
            .inner
            .report_app_view_window_visibility(window_id, stream_id, visible)
            .await?)
    }

    /// Reports the local presentation tier of a remote application window.
    pub async fn report_app_view_window_presence(
        &self,
        window_id: u64,
        stream_id: u64,
        presence: crate::AppViewWindowPresence,
    ) -> Result<()> {
        Ok(self
            .features()
            .report_app_view_window_presence(window_id, stream_id, presence)
            .await?)
    }

    /// Updates which of the addressed application's windows carry video.
    pub async fn set_app_view_windows_subscribed(
        &self,
        update: crate::AppViewWindowSubscription,
    ) -> Result<()> {
        Ok(self
            .features()
            .set_app_view_windows_subscribed(update)
            .await?)
    }

    /// Requests a keyframe for an application window stream.
    pub async fn request_app_view_keyframe(&self, stream_id: u64) -> Result<()> {
        Ok(self.features().request_app_view_keyframe(stream_id).await?)
    }

    /// Returns the latest decoded frame rate for each application window stream.
    pub fn app_view_display_fps(&self) -> std::collections::BTreeMap<u64, f64> {
        self.features().app_view_display_fps()
    }

    /// Watches the window inventories by application view ID.
    pub fn app_view_window_lists(
        &self,
    ) -> tokio::sync::watch::Receiver<std::collections::BTreeMap<u64, crate::AppViewWindows>> {
        self.inner.app_view_window_lists()
    }

    /// Applies a window operation to one application view.
    pub async fn operate_app_view_window_for(
        &self,
        app_view_id: u64,
        operation: crate::AppViewWindowOperation,
    ) -> Result<Option<crate::AppViewWindow>> {
        Ok(self
            .inner
            .operate_app_view_window_for(app_view_id, operation)
            .await?)
    }

    /// Resizes one application view, preserving its stable view ID.
    pub async fn resize_app_view_for(
        &self,
        app_view_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.resize_app_view_for(app_view_id, size).await?)
    }

    /// Restores and releases one application view on the connection.
    pub async fn end_app_view_for(&self, app_view_id: u64) -> Result<()> {
        Ok(self.inner.end_app_view_for(app_view_id).await?)
    }

    /// Overrides the shortcut mapping for one application view.
    pub async fn set_app_view_key_mapping_for(
        &self,
        app_view_id: u64,
        enabled: bool,
    ) -> Result<crate::AppViewKeyMapping> {
        Ok(self
            .inner
            .set_app_view_key_mapping_for(app_view_id, enabled)
            .await?)
    }

    /// Operates on a window ID from the current inventory.
    pub async fn operate_app_view_window(
        &self,
        operation: crate::AppViewWindowOperation,
    ) -> Result<Option<crate::AppViewWindow>> {
        Ok(self.inner.operate_app_view_window(operation).await?)
    }

    /// Checks a press for native title-bar dragging without injecting it.
    pub async fn probe_app_view_drag(&self, position: crate::MouseMove) -> Result<bool> {
        Ok(self.inner.probe_app_view_drag(position).await?)
    }

    /// Probes a native drag with coordinates relative to a named stage window.
    pub async fn probe_app_view_window_drag(
        &self,
        position: crate::MouseMove,
        window_id: u64,
    ) -> Result<bool> {
        Ok(self
            .inner
            .probe_app_view_window_drag(position, window_id)
            .await?)
    }

    /// Sends window-local input to a named window on shared application video.
    pub async fn send_app_stage_pointer(
        &self,
        window_id: u64,
        pointer: crate::AppViewPointer,
    ) -> Result<()> {
        Ok(self
            .inner
            .send_app_stage_pointer(window_id, pointer)
            .await?)
    }

    /// Sends an atomic pointer event targeted at an application window stream.
    pub async fn send_app_view_pointer(&self, pointer: crate::AppViewPointer) -> Result<()> {
        Ok(self.inner.send_app_view_pointer(pointer).await?)
    }

    /// Resizes the application display and returns its effective mode and ID.
    pub async fn resize_app_view(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.resize_app_view(size).await?)
    }

    /// Ends this session's remote application and restores its windows.
    pub async fn end_app_view(&self) -> Result<()> {
        Ok(self.inner.end_app_view().await?)
    }

    /// Reports the focused display, or `None` when the session windows lose focus.
    pub async fn focus_app_view_display(&self, display_id: Option<u64>) -> Result<()> {
        Ok(self.inner.focus_app_view_display(display_id).await?)
    }

    /// Sets this run's remote application shortcut mapping.
    pub async fn set_app_view_key_mapping(
        &self,
        enabled: bool,
    ) -> Result<crate::AppViewKeyMapping> {
        Ok(self.inner.set_app_view_key_mapping(enabled).await?)
    }

    /// Replaces the current remote application if this session holds shared control.
    pub async fn take_over_app_view(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.inner.take_over_app_view(app_id, size).await?)
    }
    /// Requests quality targets within the host's congestion policy.
    pub async fn request_quality(&self, quality: QualityRequest) -> Result<()> {
        Ok(self.inner.request_quality(quality).await?)
    }
    /// Stops the picture while nobody looks at it, or brings it back; the session stays connected.
    pub async fn set_video_paused(&self, paused: bool) -> Result<()> {
        Ok(self.inner.set_video_paused(paused).await?)
    }
    /// Returns the current complete grants.
    pub fn permissions(&self) -> Vec<Permission> {
        self.inner.permissions()
    }
    /// Sends ordered pointer, physical-key or committed text input.
    pub async fn send_input(&self, event: InputEvent) -> Result<()> {
        Ok(self.inner.send_input(event).await?)
    }
    /// Sends UTF-8 data over the encrypted Chat channel.
    pub async fn send_chat(&self, text: impl Into<String>) -> Result<()> {
        Ok(self.inner.send_chat(text).await?)
    }
    /// Receives one encrypted Chat response.
    pub async fn recv_chat(&mut self) -> Result<String> {
        Ok(self.inner.recv_chat().await?)
    }
    /// Returns current path and measured video/latency statistics.
    pub fn statistics(&self) -> Statistics {
        self.inner.statistics()
    }

    /// Takes transport and media timings accumulated since the previous sample.
    #[cfg(feature = "unstable-internal")]
    pub fn take_diagnostics(&self) -> Option<crate::unstable_internal::SessionDiagnostics> {
        self.inner.take_diagnostics()
    }
    /// Completes encrypted Close/echo and joins the driver.
    pub async fn close(&mut self) -> Result<()> {
        self.inner.close().await?;
        drop(self.activity.lock().expect("session lease poisoned").take());
        Ok(())
    }
}
