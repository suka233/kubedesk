use std::{
    cell::Cell,
    future::Future,
    net::SocketAddr,
    rc::Rc,
    sync::{Arc, Mutex},
};

use async_trait::async_trait;
use kd_crypto::PublicIdentity;
use kd_proto::v1::{self as wire, session_message::Payload};
use kd_session::{
    Role, ViewerSession,
    core::Password,
    runtime::{SessionInfo, ViewerDelegate},
};
use tokio::task::JoinHandle;
use zeroize::Zeroizing;

use crate::{
    ConnectionPath, Error, InputEvent, Node, PeerInfo, Permission, Result, SessionPath, Statistics,
    VideoFrame, WindowsSessionCandidate, WindowsSessionPhase, WindowsSessionSelection,
    WindowsSessionSelector, WindowsSessions,
    control_switch::{
        ReverseRoute, SwitchEndpoint, SwitchEndpointAddress, SwitchInitiator, SwitchTarget,
    },
    node::{OFFLINE_TOKEN, direct_prelude},
    race::{self, Attempt, Candidate},
    saved_password::SavedPassword,
};

/// Identity notifications delivered before viewer authentication.
pub trait ConnectDelegate {
    /// Presents SAS and first-use status for out-of-band comparison.
    fn show_sas(&self, peer: &PeerInfo);
    /// An authenticated host is awaiting local approval, with its advertised timeout.
    fn waiting_approval(&self, _timeout: std::time::Duration) {}
    /// The host accepted reboot and the controller is waiting for its startup service.
    fn waiting_restart(&self) {}
    /// Confirms replacing an existing cached key. The default rejects the change.
    fn confirm_peer_key_changed(&self, _cached: &str, _peer: &PeerInfo) -> bool {
        false
    }
}

/// Viewer authentication, requested permissions and path selection.
#[derive(Clone)]
pub struct ConnectConfig {
    /// Account display name to advertise after the encrypted handshake.
    pub account_display_name: Option<String>,
    /// Advertises a command-line controller rather than its operating system.
    pub command_line: bool,
    /// Suppresses only presence negotiation for compatibility testing.
    pub legacy_presence: bool,
    /// Password supplied to PAKE; never sent as plaintext.
    pub password: Option<String>,
    /// Required path, or Auto with the short direct-preference window.
    pub path: ConnectionPath,
    /// Explicitly permits replacing a changed peer key for this connection.
    pub accept_new_key: bool,
    /// Requested grants; the host returns their authorized intersection.
    pub permissions: Vec<Permission>,
    /// Identity and SAS UI callback.
    pub delegate: Option<Rc<dyn ConnectDelegate>>,
    /// Optional clipboard adapter; None opens the system clipboard on explicit enable.
    pub clipboard: Option<Arc<dyn kd_clipboard::Clipboard>>,
    /// Exchanges clipboard items through the feature API when no adapter was supplied.
    pub app_clipboard: bool,
    /// Overrides where the sound of the device is played.
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn crate::AudioBackend>,
    /// Override the controller's microphone and playback devices for calls.
    #[cfg(feature = "audio")]
    pub voice: Option<Arc<dyn crate::VoiceBackend>>,
    /// Optional one-use server authorization code; local authentication still applies.
    pub connect_code: String,
    /// Prepares a local recording destination before authentication.
    pub recording: Option<std::path::PathBuf>,
    /// Preferred decoder for this connection, or `None` for automatic negotiation.
    pub preferred_video_codec: Option<wire::Codec>,
    /// Locally suppresses keyboard and pointer input.
    pub view_only: bool,
    /// Uses Mac modifier positions when a non-Mac controller connects to a Mac.
    pub mac_shortcut_mapping: bool,
    /// Where the session starts composing text.
    pub input_method_mode: wire::InputMethodMode,
    /// Selects a Windows desktop during connection, when the installed service supports it.
    pub windows_session: Option<WindowsSessionSelector>,
    /// Enables a desktop application to negotiate an explicit role switch.
    pub switch_control: bool,
    /// The viewer draws a local pointer and can receive filtered remote positions.
    pub cursor_follow: bool,
    /// Leave the main display unsubscribed until the viewer selects a video source.
    pub defer_display_selection: bool,
}
impl Default for ConnectConfig {
    fn default() -> Self {
        Self {
            account_display_name: None,
            command_line: false,
            legacy_presence: false,
            password: None,
            path: ConnectionPath::Auto,
            accept_new_key: false,
            permissions: crate::policy::supported_permissions()
                .into_iter()
                .filter(|permission| *permission != Permission::Agent)
                .collect(),
            delegate: None,
            clipboard: None,
            app_clipboard: false,
            #[cfg(feature = "audio")]
            audio: Arc::new(crate::NativeAudio),
            #[cfg(feature = "audio")]
            voice: cfg!(any(windows, target_os = "macos", target_os = "ios"))
                .then(|| Arc::new(crate::NativeVoice) as Arc<_>),
            connect_code: String::new(),
            recording: None,
            preferred_video_codec: None,
            view_only: false,
            mac_shortcut_mapping: true,
            input_method_mode: wire::InputMethodMode::Local,
            windows_session: None,
            switch_control: false,
            cursor_follow: false,
            defer_display_selection: false,
        }
    }
}

struct ViewerCallbacks<'a> {
    password: Option<&'a str>,
    accept_new_key: bool,
    delegate: Option<Rc<dyn ConnectDelegate>>,
    fixed_only: bool,
    prefer_one_time: bool,
    password_choice: &'a Cell<PasswordChoice>,
}

#[async_trait(?Send)]
impl ViewerDelegate for ViewerCallbacks<'_> {
    async fn password(&self, offered: &[wire::PasswordKind]) -> Option<Password> {
        let password = self.password?;
        let fixed = offered.contains(&wire::PasswordKind::Fixed);
        let one_time = offered.contains(&wire::PasswordKind::OneTime);
        if self.fixed_only && !fixed {
            return None;
        }
        let kind = if self.prefer_one_time && one_time {
            wire::PasswordKind::OneTime
        } else if fixed {
            wire::PasswordKind::Fixed
        } else {
            *offered.first()?
        };
        self.password_choice.set(PasswordChoice {
            offered_both: fixed && one_time,
            selected: Some(kind),
        });
        Some(Password::new(kind, password.as_bytes().to_vec()))
    }
    async fn show_sas(&self, info: &SessionInfo) {
        if let Some(delegate) = &self.delegate {
            delegate.show_sas(&info.into());
        } else {
            tracing::info!(sas = %info.sas, fingerprint = %info.peer_identity.fingerprint(), first_use = matches!(info.tofu, kd_crypto::TofuResult::New), "Compare SAS with the controlled device");
        }
    }
    async fn waiting_approval(&self, timeout: std::time::Duration) {
        if let Some(delegate) = &self.delegate {
            delegate.waiting_approval(timeout);
        }
    }
    async fn confirm_peer_key_changed(&self, info: &SessionInfo) -> bool {
        let cached = match info.tofu {
            kd_crypto::TofuResult::Changed { cached } => cached.fingerprint(),
            _ => return false,
        };
        self.accept_new_key
            || self
                .delegate
                .as_ref()
                .is_some_and(|delegate| delegate.confirm_peer_key_changed(&cached, &info.into()))
    }
}

/// Authenticated viewer with latest-frame delivery, ordered input and encrypted chat.
/// Call `close` to complete Close/echo. Drop cancels the driver and closes its link.
pub struct RemoteSession {
    _node: Arc<Node>,
    peer: PeerInfo,
    peer_platform: wire::Platform,
    path: SessionPath,
    traffic: kd_session::runtime::SessionTraffic,
    recovery: Option<tokio::sync::watch::Receiver<kd_session::runtime::MigrationStatus>>,
    _paths: Option<crate::paths::PathMonitor>,
    local_close: tokio::sync::watch::Receiver<Option<wire::CloseReason>>,
    viewer: kd_session::runtime::ViewerHandle,
    frames: kd_session::runtime::FrameReceiver,
    features: crate::FeatureHandle,
    chat: tokio::sync::broadcast::Receiver<crate::FeatureEvent>,
    session_id: String,
    rendezvous_id: Option<String>,
    password_saved: bool,
    task: Option<JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>>,
    completed: tokio::sync::watch::Receiver<bool>,
    switch: Option<SwitchInitiator>,
    second_screen: Option<crate::second_screen::Session>,
    companion: Option<crate::second_screen::Companion>,
}

/// A cloneable controller for Windows desktop selection while video is consumed elsewhere.
#[derive(Clone)]
pub struct WindowsSessionControl(kd_session::runtime::ViewerHandle);

impl WindowsSessionControl {
    /// Observes the authenticated candidate inventory and selected desktop.
    pub fn subscribe(&self) -> tokio::sync::watch::Receiver<WindowsSessions> {
        self.0
            .windows_sessions()
            .expect("negotiated Windows session control")
    }

    /// Selects or switches to this exact login.
    pub async fn select(
        &self,
        candidate: &WindowsSessionCandidate,
    ) -> Result<WindowsSessionSelection> {
        Ok(self.0.select_windows_session(candidate).await?)
    }
}

#[derive(Clone, Default)]
struct ViewerAttempt<'a> {
    password: Option<&'a str>,
    fixed_only: bool,
    unattended_only: bool,
    lost_session: Option<[u8; 32]>,
    expected_key: Option<PublicIdentity>,
    prefer_one_time: bool,
    password_choice: Rc<Cell<PasswordChoice>>,
    switch: Option<Rc<SwitchTarget>>,
    second_screen: Option<(
        crate::second_screen::Screen,
        Option<crate::second_screen::Side>,
    )>,
    #[cfg(feature = "recording")]
    recording: Rc<std::cell::RefCell<Option<kd_session::runtime::RecordingFile>>>,
}

#[derive(Clone, Copy, Default)]
struct PasswordChoice {
    offered_both: bool,
    selected: Option<wire::PasswordKind>,
}

fn password_rejected(error: &Error) -> bool {
    matches!(
        error,
        Error::Session(
            kd_session::Error::Crypto(kd_crypto::Error::AuthenticationFailed)
                | kd_session::Error::Authentication(wire::AuthStatus::InvalidCredentials)
        )
    )
}

impl ViewerAttempt<'_> {
    fn retry_password(&self, result: &Result<RemoteSession>) -> bool {
        !self.fixed_only
            && self.password.is_some()
            && self.password_choice.get().offered_both
            && result.as_ref().is_err_and(password_rejected)
    }
}

impl Node {
    /// Adopts a service-proven reverse connection in the interactive desktop.
    pub async fn adopt_switch(
        self: &Arc<Self>,
        endpoint: SwitchEndpoint,
        service: SwitchEndpointAddress,
    ) -> Result<RemoteSession> {
        let (link, stream, info, credential) = endpoint.accept(service).await?;
        let scope = info
            .direct
            .map(|address| format!("direct:{address}"))
            .unwrap_or_else(|| info.server.unwrap_or_default());
        let peer = PublicIdentity::from_bytes(info.peer_key)?;
        let session = kd_session::SecureSession::adopt_controller(
            link,
            stream,
            PublicIdentity::from_bytes(info.local_key)?,
            peer,
            &mut self.peer_store(&scope),
        )
        .await
        .map_err(race::key_error)?;
        if let kd_crypto::TofuResult::Changed { cached } = session.info().tofu {
            return Err(Error::PeerKeyChanged {
                cached: cached.fingerprint(),
                presented: peer.fingerprint(),
            });
        }
        race::select_single(&session, info.path).await?;
        let route = match info.direct {
            Some(address) => ReverseRoute::Direct(address),
            None => ReverseRoute::Device(session.info().peer.id.clone()),
        };
        let candidate = Candidate {
            session,
            source_ip: None,
            path: info.path,
            probes: Vec::new(),
            mode: ConnectionPath::Auto,
            kvm: false,
            desktop_handoff: false,
            companion_display: None,
        };
        let target = SwitchTarget {
            route,
            host_key: peer,
            credential,
        };
        let attempt = ViewerAttempt {
            switch: Some(Rc::new(target)),
            ..Default::default()
        };
        let session = self
            .start_viewer(candidate, &scope, switch_config(), info.session_id, attempt)
            .await?;
        session.wait_for_switch_frame().await?;
        Ok(session)
    }

    /// Opens the reverse session with the exact key and one-use grant from the original session.
    pub async fn connect_switch(self: &Arc<Self>, target: SwitchTarget) -> Result<RemoteSession> {
        let route = target.route.clone();
        let key = target.host_key.to_bytes();
        let attempt = ViewerAttempt {
            switch: Some(Rc::new(target)),
            ..Default::default()
        };
        let config = switch_config();
        let session = match route {
            ReverseRoute::Device(id) => self.connect_once(&id, config, attempt).await?,
            ReverseRoute::Direct(addr) => {
                self.connect_direct_once(addr, Some(key), config, attempt)
                    .await?
            }
        };
        session.wait_for_switch_frame().await?;
        Ok(session)
    }

    /// Requests an ID-based connection, races complete Noise handshakes and authenticates.
    pub async fn connect(
        self: &Arc<Self>,
        target_id: &str,
        mut config: ConnectConfig,
    ) -> Result<RemoteSession> {
        let password = config.password.take().map(Zeroizing::new);
        let attempt = ViewerAttempt {
            password: password.as_ref().map(|value| value.as_str()),
            ..Default::default()
        };
        self.connect_password(target_id, config, attempt).await
    }

    /// Connects by device ID, using a local fixed password when none was supplied.
    /// Saves a supplied password only if it passed fixed-password authentication.
    pub async fn connect_with_saved_password(
        self: &Arc<Self>,
        target_id: &str,
        config: ConnectConfig,
        remember: bool,
    ) -> Result<RemoteSession> {
        self.connect_using_saved_password(target_id, config, remember, ViewerAttempt::default())
            .await
    }

    /// Opens a fresh session in place of a lost one using only noninteractive authorization. The
    /// host may still hold the authorization of the lost session. Otherwise a server device ID may
    /// use its saved fixed password, and direct addresses use host policy alone.
    pub async fn connect_unattended(
        self: &Arc<Self>,
        target: &str,
        lost: &RemoteSession,
        mut config: ConnectConfig,
    ) -> Result<RemoteSession> {
        let expected_key = lost.peer.public_key;
        config.accept_new_key = false;
        config.delegate = None;
        config.connect_code.clear();
        config.password = None;
        let attempt = ViewerAttempt {
            expected_key: Some(PublicIdentity::from_bytes(expected_key)?),
            unattended_only: true,
            lost_session: lost.recovery_id(),
            ..Default::default()
        };
        if let Ok(address) = target.parse() {
            self.connect_direct_once(address, Some(expected_key), config, attempt)
                .await
        } else {
            self.connect_using_saved_password(target, config, false, attempt)
                .await
        }
    }

    async fn connect_using_saved_password(
        self: &Arc<Self>,
        target_id: &str,
        mut config: ConnectConfig,
        remember: bool,
        attempt: ViewerAttempt<'_>,
    ) -> Result<RemoteSession> {
        let supplied = config.password.take().map(Zeroizing::new);
        let (entry, stored) = if remember || supplied.is_none() {
            let node = self.clone();
            let peer = target_id.to_owned();
            let use_stored = supplied.is_none();
            tokio::task::spawn_blocking(move || {
                let entry = node.saved_password(&peer)?;
                let stored = match &entry {
                    Some(entry) if use_stored => {
                        entry.read().map_err(Error::SavedPasswordStorage)?
                    }
                    _ => None,
                };
                Ok::<_, Error>((entry, stored))
            })
            .await
            .map_err(std::io::Error::other)??
        } else {
            (None, None)
        };
        let attempt = ViewerAttempt {
            password: supplied
                .as_ref()
                .or(stored.as_ref())
                .map(|value| value.as_str()),
            fixed_only: stored.is_some(),
            ..attempt
        };
        let result = self
            .connect_password(target_id, config, attempt.clone())
            .await;
        let fixed = attempt.password_choice.get().selected == Some(wire::PasswordKind::Fixed);
        match result {
            Ok(mut session) => {
                if remember
                    && fixed
                    && let (Some(entry), Some(password)) = (entry, supplied)
                {
                    match tokio::task::spawn_blocking(move || entry.write(&password))
                        .await
                        .map_err(std::io::Error::other)
                        .and_then(|result| result)
                    {
                        Ok(()) => session.password_saved = true,
                        Err(error) => tracing::warn!(%error, "Could not save connection password"),
                    }
                }
                Ok(session)
            }
            Err(error) => {
                if fixed
                    && password_rejected(&error)
                    && let (Some(entry), Some(rejected)) = (entry, stored)
                {
                    tokio::task::spawn_blocking(move || entry.forget_if_unchanged(&rejected))
                        .await
                        .map_err(std::io::Error::other)?
                        .map_err(Error::SavedPasswordStorage)?;
                    return Err(Error::SavedPasswordRejected);
                }
                Err(error)
            }
        }
    }

    /// Checks the local store for this device on the configured server.
    pub fn has_saved_password(&self, peer: &str) -> Result<bool> {
        match self.saved_password(peer)? {
            Some(entry) => Ok(entry.read().map_err(Error::SavedPasswordStorage)?.is_some()),
            None => Ok(false),
        }
    }

    /// Removes this device's saved password on the configured server.
    pub fn forget_password(&self, peer: &str) -> Result<()> {
        if let Some(entry) = self.saved_password(peer)? {
            entry.forget().map_err(Error::SavedPasswordStorage)?;
        }
        Ok(())
    }

    fn saved_password(&self, peer: &str) -> Result<Option<SavedPassword>> {
        self.server_address()
            .filter(|_| kd_proto::validate_device_id(peer).is_ok())
            .map(|server| SavedPassword::new(&self.data_dir(), server, peer))
            .transpose()
            .map_err(Error::SavedPasswordStorage)
    }

    async fn connect_password(
        self: &Arc<Self>,
        target_id: &str,
        config: ConnectConfig,
        mut attempt: ViewerAttempt<'_>,
    ) -> Result<RemoteSession> {
        if config.path == ConnectionPath::DirectOnly {
            self.direct_endpoint()?;
        }
        if self.server.is_none() {
            return Err(Error::Offline);
        }
        let first = self
            .connect_once(target_id, config.clone(), attempt.clone())
            .await;
        if attempt.retry_password(&first) {
            attempt.prefer_one_time = true;
            attempt.password_choice.set(PasswordChoice::default());
            self.connect_once(target_id, config, attempt).await
        } else {
            first
        }
    }

    async fn connect_once(
        self: &Arc<Self>,
        target_id: &str,
        config: ConnectConfig,
        attempt: ViewerAttempt<'_>,
    ) -> Result<RemoteSession> {
        let expected = attempt
            .expected_key
            .or_else(|| attempt.switch.as_ref().map(|target| target.host_key));
        let (candidate, session_id) = self
            .server_candidate(target_id, config.path, &config.connect_code, expected)
            .await?;
        let scope = self.server.as_deref().unwrap_or_default();
        self.start_viewer(candidate, scope, config, session_id, attempt)
            .await
    }

    pub(crate) async fn server_candidate(
        &self,
        target_id: &str,
        path: ConnectionPath,
        connect_code: &str,
        expected: Option<PublicIdentity>,
    ) -> Result<(Candidate, String)> {
        kd_proto::validate_device_id(target_id)
            .map_err(|error| Error::Configuration(error.to_string()))?;
        let target_id = target_id.to_ascii_lowercase();
        let control = self.server_control().await?;
        let interfaces = self.read_interface_snapshot().await;
        let candidates = self.candidates_from_interfaces(&interfaces)?;
        self.register_viewer(&control, &candidates).await?;
        let plan = control
            .connect_request_with_code(&target_id, candidates, connect_code.to_owned())
            .await?;
        let peer_key = PublicIdentity::from_bytes(
            plan.device_public_key
                .as_slice()
                .try_into()
                .map_err(|_| Error::Connection("invalid device key".into()))?,
        )?;
        if let Some(expected) = expected
            && expected != peer_key
        {
            return Err(Error::PeerKeyChanged {
                cached: expected.fingerprint(),
                presented: peer_key.fingerprint(),
            });
        }
        let scope = self.server.as_deref().unwrap_or_default();
        let token = plan
            .token
            .as_slice()
            .try_into()
            .map_err(|_| Error::Connection("invalid session token".into()))?;
        let candidate = race::race(
            self,
            Attempt {
                role: Role::Controller,
                token,
                peer_key,
                peer_id: &target_id,
                candidates: &plan.device_candidates,
                interfaces: &interfaces,
                control: &control,
                path,
                scope,
                session_id: &plan.session_id,
            },
        )
        .await?;
        Ok((candidate, plan.session_id))
    }

    /// Connects without discovery, using the supplied key or Noise plus scoped TOFU.
    pub async fn connect_direct(
        self: &Arc<Self>,
        address: SocketAddr,
        expected_key: Option<[u8; 32]>,
        config: ConnectConfig,
    ) -> Result<RemoteSession> {
        self.connect_direct_using(address, expected_key, config, None)
            .await
    }

    /// Authenticates normally, then requests a dedicated virtual display from the peer.
    pub async fn connect_second_screen(
        &self,
        target: &str,
        config: ConnectConfig,
        remember_password: bool,
        screen: crate::second_screen::Screen,
        side: Option<crate::second_screen::Side>,
    ) -> Result<RemoteSession> {
        let node = self.own.upgrade().ok_or(Error::Closed)?;
        if let Ok(address) = target.parse() {
            node.connect_direct_using(address, None, config, Some((screen, side)))
                .await
        } else {
            node.connect_using_saved_password(
                target,
                config,
                remember_password,
                ViewerAttempt {
                    second_screen: Some((screen, side)),
                    ..Default::default()
                },
            )
            .await
        }
    }

    async fn connect_direct_using(
        self: &Arc<Self>,
        address: SocketAddr,
        expected_key: Option<[u8; 32]>,
        mut config: ConnectConfig,
        second_screen: Option<(
            crate::second_screen::Screen,
            Option<crate::second_screen::Side>,
        )>,
    ) -> Result<RemoteSession> {
        // Keep the retry state out of callers that compose connection futures.
        Box::pin(async move {
            let password = config.password.take().map(Zeroizing::new);
            let mut attempt = ViewerAttempt {
                password: password.as_ref().map(|value| value.as_str()),
                second_screen,
                ..Default::default()
            };
            let first = self
                .connect_direct_once(address, expected_key, config.clone(), attempt.clone())
                .await;
            if attempt.retry_password(&first) {
                attempt.prefer_one_time = true;
                attempt.password_choice.set(PasswordChoice::default());
                self.connect_direct_once(address, expected_key, config, attempt)
                    .await
            } else {
                first
            }
        })
        .await
    }

    async fn connect_direct_once(
        self: &Arc<Self>,
        address: SocketAddr,
        expected_key: Option<[u8; 32]>,
        config: ConnectConfig,
        attempt: ViewerAttempt<'_>,
    ) -> Result<RemoteSession> {
        if config.path == ConnectionPath::RelayOnly {
            return Err(Error::Configuration(
                "direct connections cannot require a relay".into(),
            ));
        }
        let scope = format!("direct:{address}");
        let candidate = self
            .direct_candidate(address, expected_key, "", &scope)
            .await?;
        self.start_viewer(candidate, &scope, config, String::new(), attempt)
            .await
    }

    pub(crate) async fn direct_candidate(
        &self,
        address: SocketAddr,
        expected_key: Option<[u8; 32]>,
        peer_id: &str,
        scope: &str,
    ) -> Result<Candidate> {
        let expected = expected_key.map(PublicIdentity::from_bytes).transpose()?;
        let endpoint = self.direct_endpoint()?;
        let interfaces = self.read_interface_snapshot().await;
        let link = if let Some(key) = expected {
            endpoint.connect(address, key.to_bytes()).await?
        } else {
            endpoint.connect_unpinned(address).await?
        };
        let tls_key = PublicIdentity::from_bytes(link.peer_public_key())?;
        direct_prelude(&link, OFFLINE_TOKEN).await?;
        let mut candidate = race::handshake(
            self,
            Box::new(link),
            Role::Controller,
            peer_id,
            Some(tls_key),
            scope,
            Some(&interfaces),
        )
        .await?;
        candidate.mode = ConnectionPath::DirectOnly;
        race::select_single(&candidate.session, candidate.path).await?;
        Ok(candidate)
    }

    fn start_viewer(
        self: &Arc<Self>,
        candidate: Candidate,
        scope: &str,
        config: ConnectConfig,
        session_id: String,
        attempt: ViewerAttempt<'_>,
    ) -> impl Future<Output = Result<RemoteSession>> {
        // Keep viewer setup off the stack of direct, rendezvous and reverse callers.
        Box::pin(self.start_viewer_inner(candidate, scope, config, session_id, attempt))
    }

    async fn start_viewer_inner(
        self: &Arc<Self>,
        mut candidate: Candidate,
        scope: &str,
        mut config: ConnectConfig,
        session_id: String,
        attempt: ViewerAttempt<'_>,
    ) -> Result<RemoteSession> {
        if let Some((screen, _)) = attempt.second_screen {
            if !self.cast_policy().second_screen {
                return Err(crate::second_screen::failure(
                    wire::SecondScreenStatus::PolicyDenied,
                ));
            }
            kd_session::runtime::validate_cast_screen(&screen).map_err(|_| {
                crate::second_screen::failure(wire::SecondScreenStatus::Unsupported)
            })?;
            config.permissions = kd_session::runtime::SECOND_SCREEN_PERMISSIONS.to_vec();
            config.clipboard = None;
            config.app_clipboard = false;
            config.windows_session = None;
            config.view_only = false;
            #[cfg(feature = "audio")]
            {
                config.voice = None;
            }
        }
        for permission in &config.permissions {
            if !crate::available_permissions().contains(permission) {
                return Err(kd_session::Error::Unsupported("requested permission").into());
            }
        }
        #[cfg(feature = "recording")]
        if attempt.recording.borrow().is_none() {
            // Keep the prepared destination across authentication retries.
            let recording = config
                .recording
                .as_ref()
                .map(kd_session::runtime::RecordingFile::create)
                .transpose()?;
            *attempt.recording.borrow_mut() = recording;
        }
        let callbacks = ViewerCallbacks {
            password: attempt.password,
            accept_new_key: config.accept_new_key,
            delegate: config.delegate.clone(),
            fixed_only: attempt.fixed_only,
            prefer_one_time: attempt.prefer_one_time,
            password_choice: &attempt.password_choice,
        };
        #[allow(unused_mut)]
        let mut hello = if cfg!(windows) || cfg!(all(target_os = "macos", feature = "screen")) {
            let permissions = config.permissions.clone();
            tokio::task::spawn_blocking(move || kd_session::runtime::viewer_hello(&permissions))
                .await
                .map_err(|_| kd_session::Error::Closed)?
        } else {
            kd_session::runtime::viewer_hello(&config.permissions)
        };
        if let Some(selector) = &config.windows_session {
            selector.advertise(&mut hello);
        }
        #[cfg(feature = "audio")]
        if config.voice.is_some() {
            kd_session::runtime::advertise_voice(
                &mut hello,
                config.permissions.contains(&Permission::Voice),
            );
            kd_session::runtime::advertise_group_voice(&mut hello);
        }
        hello.platform = crate::node::platform() as i32;
        hello.unattended_only = attempt.unattended_only;
        hello.lost_session = attempt.lost_session.map(Vec::from).unwrap_or_default();
        hello.participant_is_cli = config.command_line;
        hello.participant_name = config
            .account_display_name
            .as_deref()
            .map(kd_session::runtime::collaboration_display_name)
            .unwrap_or_default();
        if config.legacy_presence
            && let Some(caps) = &mut hello.capabilities
        {
            caps.channels
                .retain(|&channel| channel != wire::ChannelKind::Presence as i32);
            caps.features.retain(|&feature| {
                !matches!(
                    wire::Feature::try_from(feature),
                    Ok(wire::Feature::Collaboration
                        | wire::Feature::GroupChat
                        | wire::Feature::GroupVoice
                        | wire::Feature::SharedAnnotation)
                )
            });
        }
        if config.switch_control
            && let Some(capabilities) = &mut hello.capabilities
        {
            capabilities
                .features
                .push(wire::Feature::ControlSwitch as i32);
        }
        if let Some(target) = &attempt.switch {
            hello.switch_credential = target.credential.to_vec();
            if let Some(caps) = &mut hello.capabilities {
                caps.channels
                    .retain(|value| *value != wire::ChannelKind::Annotation as i32);
                caps.features
                    .retain(|value| *value != wire::Feature::Annotation as i32);
            }
        }
        if config.cursor_follow && config.permissions.contains(&Permission::Input) {
            kd_session::runtime::advertise_cursor_follow(&mut hello);
        }
        #[cfg(feature = "recording")]
        {
            hello.recording_ready = attempt.recording.borrow().is_some();
        }
        #[cfg(not(feature = "recording"))]
        if config.recording.is_some() {
            return Err(kd_session::Error::Unsupported("recording").into());
        }
        #[cfg(any(target_os = "android", target_os = "ios"))]
        if let Some(capabilities) = &mut hello.capabilities {
            // Mobile renderers are verified with H.264 and VP9/VP8 decoding. Keep
            // negotiation on those paths even when the OS advertises other formats.
            capabilities.codecs.retain(|codec| {
                [wire::Codec::H264, wire::Codec::Vp9, wire::Codec::Vp8]
                    .iter()
                    .any(|kept| *codec == *kept as i32)
            });
        }
        if let Some(codec) = config.preferred_video_codec {
            kd_session::runtime::prefer_video_codec(&mut hello, codec);
        }
        hello.second_screen = cfg!(all(feature = "screen", feature = "input"));
        if let Some((screen, side)) = attempt.second_screen {
            hello.second_screen_setup = Some(Box::new(wire::SecondScreenSetup {
                side: side.unwrap_or_default() as i32,
                screen: Some(screen),
                parent_token: Vec::new(),
                use_preferred_side: side.is_none(),
            }));
            kd_session::runtime::second_screen_media(&mut hello);
        }
        candidate
            .session
            .authenticate_viewer(hello, &callbacks, &mut self.peer_store(scope))
            .await
            .map_err(race::key_error)?;
        if config.permissions.contains(&Permission::Agent)
            && !candidate
                .session
                .ready()
                .expect("authenticated")
                .permissions
                .contains(&Permission::Agent)
        {
            let _ = candidate
                .session
                .close(wire::CloseReason::PermissionDenied)
                .await;
            candidate.session.shutdown().await;
            return Err(kd_session::Error::PermissionDenied.into());
        }
        self.start_viewer_runtime(candidate, scope, config, session_id, attempt, None)
            .await
    }

    pub(crate) async fn start_cast_viewer(
        self: &Arc<Self>,
        candidate: Candidate,
        scope: &str,
        session_id: String,
        physical_display: Option<u32>,
    ) -> Result<RemoteSession> {
        let grants = &candidate
            .session
            .ready()
            .expect("accepted cast")
            .permissions;
        let config = ConnectConfig {
            permissions: grants.clone(),
            view_only: !grants.contains(&Permission::Input),
            ..Default::default()
        };
        let session = self
            .start_viewer_runtime(
                candidate,
                scope,
                config,
                session_id,
                ViewerAttempt::default(),
                physical_display,
            )
            .await?;
        #[cfg(feature = "audio")]
        if session.permissions().contains(&Permission::Audio) {
            // Connecting the viewer must also succeed when the local output is unavailable.
            let features = session.features();
            tokio::task::spawn_local(async move {
                if let Err(error) = features.set_audio_enabled(true).await {
                    tracing::debug!(%error, "cast playback unavailable");
                }
            });
        }
        Ok(session)
    }

    async fn start_viewer_runtime(
        self: &Arc<Self>,
        mut candidate: Candidate,
        scope: &str,
        config: ConnectConfig,
        session_id: String,
        attempt: ViewerAttempt<'_>,
        physical_display: Option<u32>,
    ) -> Result<RemoteSession> {
        let rendezvous_id = (!session_id.is_empty()).then(|| session_id.clone());
        let session_id = if session_id.is_empty() {
            race::local_session_id(&candidate.session)
        } else {
            session_id
        };
        let peer: PeerInfo = candidate.session.info().into();
        let cast = candidate
            .session
            .ready()
            .is_some_and(|ready| ready.cast.is_some());
        if let Err(error) = self
            .peer_store(scope)
            .commit_on_worker(
                &candidate.session.info().peer.id,
                candidate.session.info().peer_identity,
            )
            .await
        {
            let _ = candidate.session.close(wire::CloseReason::AuthFailed).await;
            candidate.session.shutdown().await;
            return Err(error);
        }
        let peer_platform = candidate
            .session
            .ready()
            .expect("authenticated")
            .peer_platform;
        let ready = candidate.session.ready().ok_or(Error::Closed)?;
        let second_screen = ready.is_second_screen();
        let channel = candidate.session.second_screen_channel();
        tracing::info!(
            offered = ready.peer_second_screen_companion,
            channel = channel.is_some(),
            "peer second-screen companion"
        );
        let companion = channel
            .clone()
            .filter(|_| ready.peer_second_screen_companion)
            .map(|channel| {
                crate::second_screen::Companion::new(
                    self.clone(),
                    peer.clone(),
                    channel,
                    if rendezvous_id.is_some() {
                        crate::cast::Route::Auto {
                            id: peer.id.clone(),
                            addresses: Vec::new(),
                            fingerprint: Some(peer.fingerprint.clone()),
                            prefer_server: true,
                        }
                    } else {
                        crate::cast::Route::Lan {
                            id: peer.id.clone(),
                            addresses: candidate.session.metrics().peer_addr.into_iter().collect(),
                            fingerprint: Some(peer.fingerprint.clone()),
                        }
                    },
                )
            });
        let recovery = candidate.session.migration_status();
        let local_close = candidate.session.local_close();
        let paths = crate::paths::start(
            self,
            &candidate.session,
            std::mem::take(&mut candidate.probes),
            candidate.mode,
            &session_id,
            Arc::new(Mutex::new(rendezvous_id.clone())),
        )
        .await?;
        #[cfg(feature = "workspace")]
        let zoom_preferences = crate::workspace_zoom::Preferences::new(
            self.clone(),
            candidate
                .session
                .info()
                .peer_identity
                .fingerprint()
                .to_string(),
        );
        let switch = candidate
            .session
            .switch_channel()
            .map(|channel| (channel, candidate.session.info().peer_identity));
        let traffic = candidate.session.traffic();
        let initial = if second_screen {
            let state = candidate.session.recv_second_screen_startup().await?;
            Some(crate::second_screen::check_initial_state(state)?)
        } else {
            None
        };
        let (driver, viewer, frames) = ViewerSession::new(candidate.session)?;
        let driver = driver
            .with_preferred_video_codec(config.preferred_video_codec)
            .with_keyboard_settings(
                config.mac_shortcut_mapping,
                config.input_method_mode,
                config.view_only,
            );
        #[cfg(feature = "recording")]
        if let Some(recording) = attempt.recording.borrow_mut().take() {
            viewer.attach_recording(recording)?;
        }
        #[cfg(not(feature = "recording"))]
        let _ = attempt;
        let (driver, features) = driver.with_features(kd_session::runtime::FeatureOptions {
            clipboard: config.clipboard,
            app_clipboard: config.app_clipboard,
            #[cfg(feature = "audio")]
            audio: config.audio,
            #[cfg(feature = "audio")]
            voice: config.voice,
            native_clipboard: !cast,
            #[cfg(feature = "workspace")]
            workspace_zoom: Some(Arc::new(zoom_preferences)),
            ..Default::default()
        });
        let chat = features.subscribe();
        let (completion, completed) = tokio::sync::watch::channel(false);
        let driver = async move {
            #[cfg(windows)]
            let _timer_resolution = crate::windows_timer::Resolution::request();
            let result = driver.run().await;
            completion.send_replace(true);
            result
        };
        // The Windows viewer has no capture or injection objects tied to the
        // platform thread. Drain decoded frames even while the UI is busy.
        #[cfg(windows)]
        let task = tokio::spawn(driver);
        #[cfg(not(windows))]
        let task = tokio::task::spawn_local(driver);
        let setup = async {
            if let Some(mut windows) = viewer.windows_sessions() {
                let initial = tokio::time::timeout(
                    std::time::Duration::from_secs(30),
                    windows
                        .wait_for(|state| state.status.phase() != WindowsSessionPhase::Unspecified),
                )
                .await
                .map_err(|_| kd_session::Error::Timeout)?
                .map_err(|_| kd_session::Error::Closed)?
                .clone();
                if let Some(selector) = &config.windows_session {
                    let candidate = selector
                        .resolve(initial.candidates())
                        .map_err(windows_selection_error)?;
                    if initial.status.phase() != WindowsSessionPhase::Active
                        || initial.current() != Some(candidate)
                    {
                        let selection = viewer.select_windows_session(candidate).await?;
                        if selection != WindowsSessionSelection::Selected {
                            return Err(windows_selection_error(selection));
                        }
                    }
                }
            } else {
                if config.windows_session.is_some() {
                    return Err(kd_session::Error::Unsupported("Windows session selection").into());
                }
                if viewer.permissions().contains(&Permission::View)
                    && !viewer.permissions().contains(&Permission::Agent)
                    && !config.defer_display_selection
                {
                    let displays = viewer.wait_displays().await?;
                    if let Some(display) = displays
                        .displays
                        .iter()
                        .find(|display| display.primary)
                        .or(displays.displays.first())
                    {
                        viewer.select_display(display.id).await?;
                    }
                }
            }
            Ok(())
        }
        .await;
        if let Err(error) = setup {
            let _ = viewer.close(wire::CloseReason::Normal).await;
            return Err(error);
        }
        let switch = switch.map(|(channel, peer)| SwitchInitiator {
            channel,
            peer,
            direct: rendezvous_id.is_none(),
            session_id: session_id.clone(),
            viewer: viewer.clone(),
            running: Default::default(),
            next_id: Arc::new(std::sync::atomic::AtomicU64::new(1)),
        });
        let mut session = RemoteSession {
            _node: self.clone(),
            peer,
            peer_platform,
            path: candidate.path,
            traffic,
            recovery,
            _paths: paths,
            local_close,
            viewer,
            frames,
            chat,
            features,
            session_id,
            rendezvous_id,
            password_saved: false,
            task: Some(task),
            completed,
            switch,
            second_screen: None,
            companion,
        };
        if let (Some(initial), Some(channel)) = (initial, channel) {
            session.second_screen = Some(crate::second_screen::watch_display(
                self.clone(),
                &session,
                channel,
                initial,
                session.recovery.clone(),
                physical_display,
            ));
        }
        if let Some(companion) = &session.companion {
            self.register_second_screen_companion(&session.session_id, companion.clone());
            companion.restore_preference();
        }
        #[cfg(feature = "assist")]
        if !cast
            && !second_screen
            && attempt.switch.is_none()
            && session.windows_sessions().is_none_or(|windows| {
                windows.borrow().status.phase() == WindowsSessionPhase::Active
            })
            && let Ok(Ok(macs)) = tokio::time::timeout(
                std::time::Duration::from_secs(2),
                session.features.remote_macs(),
            )
            .await
            && !macs.is_empty()
        {
            let node = self.clone();
            let id = session.peer.id.clone();
            tokio::task::spawn_blocking(move || node.remember_macs(&id, macs))
                .await
                .map_err(std::io::Error::other)??;
        }
        Ok(session)
    }
}

fn switch_config() -> ConnectConfig {
    ConnectConfig {
        permissions: kd_session::runtime::SWITCH_PERMISSIONS.to_vec(),
        switch_control: true,
        ..Default::default()
    }
}

fn windows_selection_error(selection: WindowsSessionSelection) -> Error {
    kd_session::Error::Remote(format!(
        "Windows session selection: {}",
        selection
            .as_str_name()
            .trim_start_matches("WINDOWS_SESSION_SELECTION_")
            .to_ascii_lowercase()
    ))
    .into()
}

impl RemoteSession {
    /// Dedicated second-screen controls, when this viewer presents an extended display.
    pub fn second_screen(&self) -> Option<crate::second_screen::Session> {
        self.second_screen.clone()
    }

    /// Controls a companion cast while this authenticated remote session is active.
    pub fn second_screen_companion(&self) -> Option<crate::second_screen::Companion> {
        self.companion.clone()
    }

    pub(crate) fn cast_viewer(&self) -> kd_session::runtime::ViewerHandle {
        self.viewer.clone()
    }
    /// Whether this connection wrote or updated a locally saved fixed password.
    pub fn password_saved(&self) -> bool {
        self.password_saved
    }

    /// Returns controls for authenticated Windows desktop selection, if negotiated.
    pub fn windows_session_control(&self) -> Option<WindowsSessionControl> {
        self.viewer
            .windows_sessions()
            .map(|_| WindowsSessionControl(self.viewer.clone()))
    }
    /// Current Windows desktop inventory and state, including when a choice is pending.
    pub fn windows_sessions(&self) -> Option<tokio::sync::watch::Receiver<WindowsSessions>> {
        self.viewer.windows_sessions()
    }

    /// Selects or switches to a candidate from the authenticated inventory.
    pub async fn select_windows_session(
        &self,
        candidate: &WindowsSessionCandidate,
    ) -> Result<WindowsSessionSelection> {
        Ok(self.viewer.select_windows_session(candidate).await?)
    }

    /// Returns the role-switch initiator when the peer advertised support.
    pub fn switch_initiator(&self) -> Option<SwitchInitiator> {
        self.switch.clone()
    }

    async fn wait_for_switch_frame(&self) -> Result<()> {
        self.wait_for_first_frame()
            .await
            .then_some(())
            .ok_or(Error::Closed)
    }

    /// Waits for a decoded frame without consuming it. Returns false if the stream closes first.
    pub async fn wait_for_first_frame(&self) -> bool {
        self.frames.wait_for_frame().await
    }
    /// Operating system reported in the peer's authenticated Hello.
    pub fn peer_platform(&self) -> wire::Platform {
        self.peer_platform
    }

    /// Whether this controller and the device negotiated cursor echo suppression.
    pub fn cursor_follow(&self) -> bool {
        self.viewer.cursor_follow()
    }

    /// Latest remote cursor for a newly attached view.
    pub fn cursor_snapshot(&self) -> crate::CursorSnapshot {
        self.viewer.cursor_snapshot()
    }

    /// Requests authenticated closure; the driver completes cleanup independently.
    pub async fn request_close(&self) -> Result<()> {
        Ok(self.viewer.close(wire::CloseReason::Normal).await?)
    }

    /// Subscribes to authenticated cursor, display and permission events.
    pub fn events(&self) -> tokio::sync::broadcast::Receiver<kd_session::runtime::SessionEvent> {
        self.viewer.subscribe()
    }
    /// Remote identity and this session's SAS.
    pub fn peer(&self) -> &PeerInfo {
        &self.peer
    }
    /// Currently selected path, including authenticated upgrades and recovery.
    pub fn path(&self) -> &SessionPath {
        if let Some(status) = &self.recovery {
            let status = status.borrow();
            return SessionPath::from_preference(status.preference, status.metrics.kind);
        }
        &self.path
    }
    /// Candidate provenance and priority of the current physical path.
    pub fn path_preference(&self) -> Option<kd_session::runtime::PathPreference> {
        self.recovery
            .as_ref()
            .map(|status| status.borrow().preference)
    }
    /// Latest-frame stream; receiving does not back up video decode.
    pub async fn next_frame(&mut self) -> Option<Arc<VideoFrame>> {
        self.frames.recv().await
    }
    /// A latest-frame receiver that can be polled independently of the session.
    pub fn frame_receiver(&self) -> kd_session::runtime::FrameReceiver {
        self.frames.clone()
    }
    /// Returns the authenticated display inventory.
    pub async fn displays(&self) -> Result<wire::DisplayList> {
        Ok(self.viewer.wait_displays().await?)
    }
    /// Requests a different remote display.
    pub async fn select_display(&self, id: u64) -> Result<()> {
        Ok(self.viewer.select_display(id).await?)
    }
    /// Video codecs offered by both endpoints.
    pub fn available_video_codecs(&self) -> &[crate::VideoCodec] {
        self.viewer.available_video_codecs()
    }
    /// Current preference, with `None` selecting automatic negotiation.
    pub fn preferred_video_codec(&self) -> Option<crate::VideoCodec> {
        self.viewer.preferred_video_codec()
    }
    /// Whether both endpoints negotiated in-session codec switching.
    pub fn supports_video_codec_switch(&self) -> bool {
        self.viewer.supports_video_codec_switch()
    }
    /// Requests a session-wide codec change, or automatic selection with `None`.
    pub async fn set_preferred_video_codec(
        &self,
        codec: Option<crate::VideoCodec>,
    ) -> Result<crate::VideoCodecSwitchResult> {
        Ok(self.viewer.set_preferred_video_codec(codec).await?)
    }
    /// Whether independent video streams can be subscribed on this connection.
    pub fn supports_multiple_displays(&self) -> bool {
        self.viewer.supports_multiple_displays()
    }
    /// Returns the host's current eligibility to add a virtual display.
    pub fn virtual_display_status(&self) -> crate::VirtualDisplayStatus {
        self.viewer.virtual_display_status()
    }
    /// Returns the current subscribed IDs in presentation order.
    pub fn subscribed_displays(&self) -> Vec<u64> {
        self.viewer.subscribed_displays()
    }
    /// Replaces the subscribed display set.
    pub async fn subscribe_displays(&self, ids: Vec<u64>) -> Result<()> {
        Ok(self.viewer.subscribe_displays(ids).await?)
    }
    /// Observes the latest decoded frames for a single display.
    pub fn frames_for_display(&self, id: u64) -> crate::DisplayFrameReceiver {
        self.viewer.frames_for_display(id)
    }
    /// Observes individual decoded video frames for diagnostics.
    #[doc(hidden)]
    pub fn decoded_video_frames(&self) -> tokio::sync::broadcast::Receiver<Arc<VideoFrame>> {
        self.viewer.decoded_video_frames()
    }
    /// Creates a virtual display and returns its ID in the session inventory.
    pub async fn add_virtual_display(&self, width: u32, height: u32) -> Result<u64> {
        Ok(self.viewer.add_virtual_display(width, height).await?)
    }
    /// Removes the virtual display created by this session.
    pub async fn remove_virtual_display(&self, id: u64) -> Result<()> {
        Ok(self.viewer.remove_virtual_display(id).await?)
    }
    /// Observes current and future window matching state.
    pub fn match_window_changes(&self) -> tokio::sync::watch::Receiver<crate::MatchWindowState> {
        self.viewer.match_window_changes()
    }
    /// Starts matching the controller viewport on a virtual display.
    pub async fn start_match_window(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::MatchedDisplay> {
        Ok(self.viewer.start_match_window(size).await?)
    }
    /// Applies new viewport dimensions and HiDPI to the current match.
    pub async fn resize_match_window(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::MatchedDisplay> {
        Ok(self.viewer.resize_match_window(size).await?)
    }
    /// Ends the match and restores the host desktop.
    pub async fn end_match_window(&self) -> Result<()> {
        Ok(self.viewer.end_match_window().await?)
    }

    /// Observes the remote application's availability, display and end reason.
    pub fn app_view_changes(&self) -> tokio::sync::watch::Receiver<crate::AppViewState> {
        self.viewer.app_view_changes()
    }

    /// Lists applications and their session-local IDs.
    pub async fn list_app_view_apps(&self) -> Result<Vec<kd_proto::v1::WorkspaceApp>> {
        Ok(self.viewer.list_app_view_apps().await?)
    }

    /// Lists the top-level windows of a catalog application.
    pub async fn list_app_view_choices(
        &self,
        app_id: u64,
    ) -> Result<kd_proto::v1::AppViewWindowCatalog> {
        Ok(self.viewer.list_app_view_choices(app_id).await?)
    }

    /// Starts the view with an optional selection of windows.
    pub async fn start_app_view_selected(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
        seamless: bool,
        selection: Option<kd_proto::v1::AppViewWindowSelection>,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self
            .viewer
            .start_app_view_selected(app_id, size, seamless, selection)
            .await?)
    }

    /// Opens existing windows or a new window in the active view.
    pub async fn open_app_view_windows(
        &self,
        app_view_id: u64,
        selection: kd_proto::v1::AppViewWindowSelection,
    ) -> Result<()> {
        Ok(self
            .viewer
            .open_app_view_windows(app_view_id, selection)
            .await?)
    }

    /// Starts an application from this session's app catalog.
    pub async fn start_app_view(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.start_app_view(app_id, size).await?)
    }

    /// Starts an application in seamless mode, with a single-display fallback.
    pub async fn start_app_view_windows(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.start_app_view_windows(app_id, size).await?)
    }

    /// Takes over the application slot and requests seamless mode.
    pub async fn take_over_app_view_windows(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.take_over_app_view_windows(app_id, size).await?)
    }

    /// Watches the active application window inventory and its stream IDs.
    pub fn app_view_windows_changes(
        &self,
    ) -> tokio::sync::watch::Receiver<Option<crate::AppViewWindows>> {
        self.viewer.app_view_windows_changes()
    }
    /// Reports whether a local native app window can be seen.
    pub async fn report_app_view_window_visibility(
        &self,
        window_id: u64,
        stream_id: u64,
        visible: bool,
    ) -> Result<()> {
        Ok(self
            .viewer
            .report_app_view_window_visibility(window_id, stream_id, visible)
            .await?)
    }

    /// Watches the window inventories by application view ID.
    pub fn app_view_window_lists(
        &self,
    ) -> tokio::sync::watch::Receiver<std::collections::BTreeMap<u64, crate::AppViewWindows>> {
        self.viewer.app_view_window_lists()
    }

    /// Applies a window operation to one application view.
    pub async fn operate_app_view_window_for(
        &self,
        app_view_id: u64,
        operation: crate::AppViewWindowOperation,
    ) -> Result<Option<crate::AppViewWindow>> {
        Ok(self
            .viewer
            .operate_app_view_window_for(app_view_id, operation)
            .await?)
    }

    /// Resizes one application view, preserving its stable view ID.
    pub async fn resize_app_view_for(
        &self,
        app_view_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.resize_app_view_for(app_view_id, size).await?)
    }

    /// Restores and releases one application view on the connection.
    pub async fn end_app_view_for(&self, app_view_id: u64) -> Result<()> {
        Ok(self.viewer.end_app_view_for(app_view_id).await?)
    }

    /// Overrides the shortcut mapping for one application view.
    pub async fn set_app_view_key_mapping_for(
        &self,
        app_view_id: u64,
        enabled: bool,
    ) -> Result<crate::AppViewKeyMapping> {
        Ok(self
            .viewer
            .set_app_view_key_mapping_for(app_view_id, enabled)
            .await?)
    }

    /// Operates on a window ID from the current inventory.
    pub async fn operate_app_view_window(
        &self,
        operation: crate::AppViewWindowOperation,
    ) -> Result<Option<crate::AppViewWindow>> {
        Ok(self.viewer.operate_app_view_window(operation).await?)
    }

    /// Observes live video decoder counts indexed by display.
    pub fn video_decoder_resources(
        &self,
    ) -> tokio::sync::watch::Receiver<std::collections::BTreeMap<u64, usize>> {
        self.viewer.video_decoder_resources()
    }

    /// Checks a press for native title-bar dragging without injecting it.
    pub async fn probe_app_view_drag(&self, position: crate::MouseMove) -> Result<bool> {
        Ok(self.viewer.probe_app_view_drag(position).await?)
    }

    /// Probes a native drag with coordinates relative to a named stage window.
    pub async fn probe_app_view_window_drag(
        &self,
        position: crate::MouseMove,
        window_id: u64,
    ) -> Result<bool> {
        Ok(self
            .viewer
            .probe_app_view_window_drag(position, window_id)
            .await?)
    }

    /// Sends window-local input to a named window on shared application video.
    pub async fn send_app_stage_pointer(
        &self,
        window_id: u64,
        pointer: crate::AppViewPointer,
    ) -> Result<()> {
        if !cfg!(feature = "input") {
            return Err(kd_session::Error::Unsupported("input").into());
        }
        if self.view_only() {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        Ok(self
            .viewer
            .send_app_stage_pointer(window_id, pointer)
            .await?)
    }

    /// Sends an atomic pointer event targeted at an application window stream.
    pub async fn send_app_view_pointer(&self, pointer: crate::AppViewPointer) -> Result<()> {
        if !cfg!(feature = "input") {
            return Err(kd_session::Error::Unsupported("input").into());
        }
        if self.view_only() {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        Ok(self.viewer.send_app_view_pointer(pointer).await?)
    }

    /// Changes the viewport for the active remote application.
    pub async fn resize_app_view(
        &self,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.resize_app_view(size).await?)
    }

    /// Ends the remote application and restores its windows.
    pub async fn end_app_view(&self) -> Result<()> {
        Ok(self.viewer.end_app_view().await?)
    }

    /// Reports the display currently focused by the controller.
    pub async fn focus_app_view_display(&self, display_id: Option<u64>) -> Result<()> {
        Ok(self.viewer.focus_app_view_display(display_id).await?)
    }

    /// Sets this run's remote application shortcut mapping.
    pub async fn set_app_view_key_mapping(
        &self,
        enabled: bool,
    ) -> Result<crate::AppViewKeyMapping> {
        Ok(self.viewer.set_app_view_key_mapping(enabled).await?)
    }

    /// Takes over the remote application slot from another session.
    pub async fn take_over_app_view(
        &self,
        app_id: u64,
        size: crate::MatchWindowSize,
    ) -> Result<crate::AppViewDisplay> {
        Ok(self.viewer.take_over_app_view(app_id, size).await?)
    }
    /// Adjusts capture quality targets.
    pub async fn request_quality(&self, quality: wire::QualityRequest) -> Result<()> {
        Ok(self.viewer.request_quality(quality).await?)
    }
    /// Stops the picture of a session nobody looks at, or brings it back.
    pub async fn set_video_paused(&self, paused: bool) -> Result<()> {
        Ok(self.viewer.set_video_paused(paused).await?)
    }
    /// Enables game mode for the selected display, or restores the preceding quality.
    pub async fn set_game_mode(&self, enabled: bool, target_fps: u32) -> Result<()> {
        Ok(self.viewer.set_game_mode(enabled, target_fps).await?)
    }
    /// Current game-mode state.
    pub fn game_mode(&self) -> crate::GameModeStatus {
        self.viewer.game_mode()
    }
    /// Watches game-mode state without polling video or input.
    pub fn game_mode_changes(&self) -> tokio::sync::watch::Receiver<crate::GameModeStatus> {
        self.viewer.game_mode_changes()
    }
    /// Returns the game controls, including ordered input from native event threads.
    pub fn game_mode_control(&self) -> crate::GameModeControl {
        self.viewer.game_mode_control()
    }
    /// Returns the complete currently granted permissions.
    pub fn permissions(&self) -> Vec<Permission> {
        self.viewer.permissions()
    }
    /// Starts a recording and returns the path with the negotiated container extension.
    #[cfg(feature = "recording")]
    pub async fn start_recording(
        &self,
        path: impl AsRef<std::path::Path>,
    ) -> Result<std::path::PathBuf> {
        Ok(self.viewer.start_recording(path).await?)
    }
    /// Stops optional recording. Mandatory recording lasts until the session ends.
    #[cfg(feature = "recording")]
    pub fn stop_recording(&self) -> Result<()> {
        Ok(self.viewer.stop_recording()?)
    }
    /// Current local recording state.
    #[cfg(feature = "recording")]
    pub fn is_recording(&self) -> bool {
        self.viewer.is_recording()
    }

    /// Destination of the current recording segment.
    #[cfg(feature = "recording")]
    pub fn recording_path(&self) -> Option<std::path::PathBuf> {
        self.viewer.recording_path()
    }

    /// Paths of segments opened by the last recording.
    #[cfg(feature = "recording")]
    pub fn recorded_paths(&self) -> Vec<std::path::PathBuf> {
        self.viewer.recorded_paths()
    }
    /// Locally suppresses input, releasing held keys and buttons when enabled.
    pub async fn set_view_only(&self, enabled: bool) -> Result<()> {
        Ok(self.viewer.set_view_only(enabled).await?)
    }
    /// Current local view-only switch; this does not grant any host permission.
    pub fn view_only(&self) -> bool {
        self.viewer.view_only()
    }
    /// Current Mac shortcut mapping preference.
    pub fn mac_shortcut_mapping(&self) -> bool {
        self.viewer.mac_shortcut_mapping()
    }
    /// Releases held input and changes the Mac shortcut mapping preference.
    pub async fn set_mac_shortcut_mapping(&self, enabled: bool) -> Result<()> {
        Ok(self.viewer.set_mac_shortcut_mapping(enabled).await?)
    }
    /// Current input method mode.
    pub fn input_method_mode(&self) -> wire::InputMethodMode {
        self.viewer.input_method_mode()
    }
    /// Changes where text composition is performed.
    pub async fn set_input_method_mode(&self, mode: wire::InputMethodMode) -> Result<()> {
        Ok(self.viewer.set_input_method_mode(mode).await?)
    }
    /// Observes the latest host keyboard input source.
    pub fn remote_input_source(&self) -> tokio::sync::watch::Receiver<Option<wire::InputSource>> {
        self.viewer.remote_input_source()
    }
    /// Requests the next enabled host keyboard input source.
    pub async fn switch_remote_input_source(&self) -> Result<()> {
        Ok(self.viewer.switch_remote_input_source().await?)
    }
    /// Sends a pointer, physical key, or committed text event in order.
    pub async fn send_input(&self, event: InputEvent) -> Result<()> {
        if !cfg!(feature = "input") {
            return Err(kd_session::Error::Unsupported("input").into());
        }
        if self.view_only() {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        let payload = match event {
            InputEvent::MouseMove { display_id, x, y } => {
                Payload::MouseMove(wire::MouseMove { display_id, x, y })
            }
            InputEvent::MouseButton { button, down } => Payload::MouseButton(wire::MouseButton {
                button: button as i32,
                state: if down {
                    wire::KeyState::Down as i32
                } else {
                    wire::KeyState::Up as i32
                },
            }),
            InputEvent::Wheel { dx, dy, unit } => Payload::MouseWheel(wire::MouseWheel {
                delta_x: dx,
                delta_y: dy,
                unit: unit as i32,
                phase: None,
                momentum: None,
            }),
            InputEvent::Scroll { dx, dy, .. }
                if dx == 0.0 && dy == 0.0 && self.peer_platform == wire::Platform::Android =>
            {
                // Older Android hosts dispatch a zero-length wheel stroke as a tap.
                return Ok(());
            }
            InputEvent::Scroll {
                dx,
                dy,
                phase,
                momentum,
            } => Payload::MouseWheel(wire::MouseWheel {
                delta_x: dx,
                delta_y: dy,
                unit: wire::WheelUnit::Pixel as i32,
                phase: phase.map(|value| value as i32),
                momentum: momentum.map(|value| value as i32),
            }),
            InputEvent::Key { code, down } => {
                let usage = kd_input::mapping::code_to_hid(&code).ok_or_else(|| {
                    Error::Configuration(format!("unsupported physical key {code}"))
                })?;
                Payload::KeyEvent(wire::KeyEvent {
                    usage_code: usage.0,
                    state: if down {
                        wire::KeyState::Down as i32
                    } else {
                        wire::KeyState::Up as i32
                    },
                    modifiers: 0,
                    character: None,
                    mode: wire::KeyMode::Mapped as i32,
                })
            }
            InputEvent::Text(text) => Payload::TextInput(wire::TextInput { text }),
        };
        self.viewer.send_input(payload).await?;
        Ok(())
    }
    /// Sends UTF-8 data on the authenticated Chat channel.
    pub async fn send_chat(&self, text: impl Into<String>) -> Result<()> {
        Ok(self.features.send_chat(text).await?)
    }
    /// Receives the next chat message; event lag is returned explicitly.
    pub async fn recv_chat(&mut self) -> Result<String> {
        loop {
            if !self.permissions().contains(&Permission::Chat) {
                return Err(kd_session::Error::PermissionDenied.into());
            }
            let mut permissions = self.viewer.subscribe();
            tokio::select! {
                event = self.chat.recv() => if let crate::FeatureEvent::Chat(text) = event.map_err(|error| Error::Connection(error.to_string()))? { return Ok(text); },
                _ = self.viewer.ended() => return Err(Error::Closed),
                event = permissions.recv() => if matches!(event, Ok(kd_session::runtime::SessionEvent::Permissions(grants)) if !grants.contains(&Permission::Chat)) { return Err(kd_session::Error::PermissionDenied.into()); },
            }
        }
    }

    /// Reads shared ink, including when this controller cannot draw.
    pub fn annotation_reader(&self) -> Option<crate::AnnotationReader> {
        self.features.annotation_reader()
    }

    /// Group chat including sender metadata and the live join boundary.
    pub fn group_chat(&self) -> Option<crate::GroupChat> {
        self.features.group_chat()
    }
    pub(crate) fn recovery_id(&self) -> Option<[u8; 32]> {
        self._paths
            .as_ref()
            .map(crate::paths::PathMonitor::recovery_id)
    }

    /// Stable UI close reason when the peer or transport has ended this session.
    pub fn close_reason(&self) -> Option<&'static str> {
        use kd_session::runtime::SessionEnd;
        use wire::CloseReason;
        match self.viewer.end() {
            SessionEnd::Open => None,
            _ if self
                ._paths
                .as_ref()
                .is_some_and(|paths| paths.ended_by_policy()) =>
            {
                Some("ended_by_policy")
            }
            SessionEnd::Disconnected(_)
                if self
                    ._paths
                    .as_ref()
                    .is_some_and(|paths| paths.peer_session_lost()) =>
            {
                Some("peer_session_lost")
            }
            SessionEnd::Closed(CloseReason::DisconnectedByHost) => Some("disconnected_by_host"),
            SessionEnd::Closed(CloseReason::HostShutdown) => Some("host_shutdown"),
            SessionEnd::Closed(CloseReason::EndedByPolicy) => Some("ended_by_policy"),
            SessionEnd::Closed(CloseReason::IdleTimeout) => Some("idle_timeout"),
            SessionEnd::Closed(CloseReason::PermissionDenied) => Some("permission_denied"),
            SessionEnd::Closed(CloseReason::WindowsSessionEnded) => Some("windows_session_ended"),
            SessionEnd::Closed(CloseReason::CastReplaced) => Some("replaced"),
            SessionEnd::Closed(_) => Some("remote"),
            SessionEnd::DisconnectedBy(_) => Some("disconnected_by_participant"),
            SessionEnd::Disconnected(_) => Some("network"),
        }
    }
    /// Display name of the controller that disconnected this session, if one did.
    pub fn disconnected_by(&self) -> Option<String> {
        match self.viewer.end() {
            kd_session::runtime::SessionEnd::DisconnectedBy(name) => Some(name),
            _ => None,
        }
    }
    /// Loses the connection without telling the host.
    #[cfg(test)]
    pub(crate) fn abandon(&mut self) {
        self.task.take().expect("running session").abort();
    }
    /// Whether the session ended because its connection was lost, and neither side closed it.
    pub fn connection_lost(&self) -> bool {
        matches!(self.close_reason(), Some("peer_session_lost" | "network"))
            && self.local_close.borrow().is_none()
    }
    /// Current authenticated link health.
    pub fn link_status(&self) -> crate::LinkStatus {
        self.viewer.link_status()
    }
    /// Current host input capability, defaulting to ok for older hosts.
    pub fn host_input_status(&self) -> crate::HostInputIssue {
        self.viewer.host_input_status()
    }

    /// Whether the host's macOS login is locked, if reported.
    pub fn macos_screen_locked(&self) -> Option<bool> {
        self.viewer.macos_screen_locked()
    }
    /// Waits for session termination and returns its diagnostic.
    pub async fn wait_closed(&self) -> String {
        let end = self.viewer.ended().await;
        let mut completed = self.completed.clone();
        while !*completed.borrow_and_update() {
            if completed.changed().await.is_err() {
                break;
            }
        }
        format!("{end:?}")
    }
    /// Stable logical session ID, or a handshake-derived ID for an offline connection.
    pub fn session_id(&self) -> &str {
        &self.session_id
    }
    /// Latest rendezvous ID; relay recovery replaces it while the logical ID stays stable.
    pub fn server_session_id(&self) -> Option<String> {
        self._paths
            .as_ref()
            .and_then(|paths| paths.server_session_id())
            .or_else(|| self.rendezvous_id.clone())
    }
    /// Returns the negotiated collaboration interface for this connection.
    pub fn collaboration(&self) -> Option<kd_session::runtime::SessionCollaboration> {
        self.viewer.collaboration()
    }

    /// Permission-aware feature APIs and events.
    pub fn features(&self) -> crate::FeatureHandle {
        self.features.clone()
    }
    /// Window workspace negotiated for this remote session.
    #[cfg(feature = "workspace")]
    pub fn workspace(&self) -> Option<crate::Workspace> {
        self.features.workspace()
    }
    /// Current path, round-trip time and video throughput.
    pub fn statistics(&self) -> Statistics {
        let stats = self.viewer.stats();
        Statistics {
            path: *self.path(),
            bytes_sent: self.traffic.bytes_sent(),
            bytes_received: self.traffic.bytes_received(),
            rtt_ms: stats.rtt.as_secs_f64() * 1000.0,
            decoded_frames: stats.decoded_frames,
            dropped_frames: stats.dropped_frames,
            fps: stats.fps,
            display_frame_sizes: stats.display_frame_sizes,
            bitrate_bps: stats.bitrate_bps,
            sas: self.peer.sas.clone(),
            codec: stats
                .codec
                .map(|codec| codec.as_str_name().trim_start_matches("CODEC_").to_owned())
                .unwrap_or_default(),
        }
    }
    /// Takes transport and media timings accumulated since the previous sample.
    pub fn take_diagnostics(&self) -> Option<kd_session::runtime::SessionDiagnostics> {
        self.viewer.take_diagnostics()
    }
    /// Closes the session and joins the viewer driver. A live link exchanges a Close echo.
    pub async fn close(&mut self) -> Result<()> {
        self.rendezvous_id = self.server_session_id();
        let mut paths = self._paths.take();
        if let Some(task) = &mut self.task {
            if !task.is_finished() {
                let _ = self.viewer.close(wire::CloseReason::Normal).await;
            }
            // An offline close ends immediately. Stop any outstanding path probes
            // while the driver joins its local workers.
            if self.viewer.end() != kd_session::runtime::SessionEnd::Open {
                drop(paths.take());
            }
            let result = task.await;
            self.task = None;
            let end = result.map_err(|error| Error::Connection(error.to_string()))??;
            if let kd_session::runtime::SessionEnd::Disconnected(reason) = end {
                return Err(Error::Connection(reason));
            }
        }
        Ok(())
    }
}

impl Drop for RemoteSession {
    fn drop(&mut self) {
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}
