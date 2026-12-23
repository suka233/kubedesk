use std::{
    sync::OnceLock,
    time::{Duration, Instant, SystemTime},
};

use async_trait::async_trait;
use kd_crypto::{KnownPeers, PublicIdentity, TofuResult};
use kd_proto::NegotiatedCapabilities;
use kd_proto::v1::{
    AuthApprovalPending, AuthChoice, AuthMethod, AuthResult, AuthStatus, ChannelKind, Close,
    CloseReason, Hello, PasswordKind, Permission, SessionMessage, session_message::Payload,
};

use super::{SecureSession, SessionEnd, SessionInfo, SessionReady, media::video_codecs, message};
use crate::{
    Error, Result, Role,
    core::{
        ApprovalDecision, AuthContext, HostAuth, Password, SharedAuthPolicy, ViewerAuth,
        auth_rejection, negotiate_hello, permissions, requested_permissions,
    },
};

/// Initial grants of an authorized reverse-control connection.
pub const SWITCH_PERMISSIONS: [Permission; 4] = [
    Permission::View,
    Permission::Input,
    Permission::ClipboardRead,
    Permission::ClipboardWrite,
];

fn switch_media(negotiated: &NegotiatedCapabilities) -> bool {
    negotiated.codec.is_some()
        && [
            ChannelKind::Video,
            ChannelKind::Input,
            ChannelKind::Clipboard,
        ]
        .iter()
        .all(|channel| negotiated.channels.contains(channel))
}

fn switch_permissions(grants: &[Permission]) -> bool {
    grants.len() == SWITCH_PERMISSIONS.len()
        && SWITCH_PERMISSIONS
            .iter()
            .all(|permission| grants.contains(permission))
}

/// Authenticated controller metadata supplied to the local approval UI.
#[derive(Clone, Debug)]
pub struct ApprovalRequest {
    pub controller_name: String,
    pub controller_id: String,
    /// Controller platform from the encrypted Hello.
    pub controller_platform: kd_proto::v1::Platform,
    pub fingerprint: String,
    pub sas: String,
    pub requested_permissions: Vec<Permission>,
    /// Password factor verified by PAKE, if any.
    pub password_kind: Option<PasswordKind>,
    /// When the fixed password that passed PAKE was set, if known.
    pub fixed_password_set_at: Option<SystemTime>,
    /// The controller's optional preference for directing local approval.
    pub windows_session_hint: Option<super::WindowsSessionSelector>,
}

/// What the host still holds for a controller whose connection was lost.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Resumption {
    /// Continue with these permissions, without a password or local approval.
    Granted(Vec<Permission>),
    /// Authenticate as usual. Carries why the session the controller named cannot continue.
    Unavailable(CloseReason),
    /// The session was ended on purpose and must not come back without a person asking for it.
    Refused(Close),
}

/// Host callbacks run on the thread polling the session, with bounded approval time.
#[async_trait(?Send)]
pub trait HostDelegate {
    /// Whether the viewer should be notified that the local decision needs a person.
    fn requires_confirmation(&self, _request: &ApprovalRequest) -> bool {
        true
    }
    /// Makes the local authorization decision. The caller applies the policy timeout.
    async fn approve(&self, request: ApprovalRequest) -> ApprovalDecision;
    /// Continues a session of the authenticated controller whose connection was lost.
    /// `lost` is its recovery identifier, or empty if the controller did not name one.
    async fn resume(&self, _lost: &[u8], _requested: &[Permission]) -> Result<Resumption> {
        Ok(Resumption::Unavailable(CloseReason::Unspecified))
    }
    /// Atomically consumes a switch credential for the authenticated Noise identity.
    fn redeem_switch_credential(&self, _peer: PublicIdentity, _credential: &[u8]) -> Result<()> {
        Err(Error::Authentication(AuthStatus::InvalidCredentials))
    }
    /// The old one-time password has been removed. Install a fresh verifier in the shared policy.
    async fn one_time_password_used(&self) {}
    /// The fully authenticated runtime is starting.
    async fn session_started(&self, _info: &SessionInfo, _permissions: &[Permission]) {}
    /// Runtime cleanup has released input and stopped capture.
    async fn session_ended(&self, _end: &SessionEnd) {}
}

/// Viewer callbacks for secrets, SAS display, and explicit approval of TOFU changes.
#[async_trait(?Send)]
pub trait ViewerDelegate {
    /// Supplies an offered record. None selects local approval if offered as an alternative, otherwise cancels.
    async fn password(&self, offered: &[PasswordKind]) -> Option<Password>;
    /// Displays the six-digit SAS and first-use status for human comparison.
    async fn show_sas(&self, info: &SessionInfo);
    /// An authenticated host is waiting for its local approval decision.
    async fn waiting_approval(&self, _timeout: Duration) {}
    /// A changed cached key is never approved by default.
    async fn confirm_peer_key_changed(&self, _info: &SessionInfo) -> bool {
        false
    }
}

pub(super) fn monotonic_time() -> Duration {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    EPOCH.get_or_init(Instant::now).elapsed()
}

impl SecureSession {
    pub(super) fn peer_display_name(&self, hello: &Hello) -> String {
        let name = if !hello.participant_name.trim().is_empty() {
            hello.participant_name.as_str()
        } else if !self.info.peer.name.trim().is_empty() {
            self.info.peer.name.as_str()
        } else {
            self.info.peer.id.as_str()
        };
        super::collaboration::display_name(name)
    }

    pub(super) fn auth_context(&self) -> AuthContext {
        AuthContext {
            local: self.info.local_identity,
            peer: self.info.peer_identity,
            handshake_hash: self.info.handshake_hash,
        }
    }

    /// Reads the authenticated peer's Hello before dispatching to a desktop owner.
    #[doc(hidden)]
    pub async fn take_near_hello(&self) -> Result<Hello> {
        match self.recv_auth().await?.payload {
            Some(Payload::Hello(hello)) => {
                crate::core::validate_hello(&hello)?;
                Ok(hello)
            }
            _ => Err(Error::Protocol("expected Hello")),
        }
    }

    /// Retains an already-read Hello for the usual host authentication path.
    #[doc(hidden)]
    pub fn retain_near_hello(&mut self, hello: Hello) {
        self.incoming_hello = Some(Box::new(hello));
    }

    pub(super) async fn exchange_hello(&mut self, hello: &mut Hello) -> Result<Hello> {
        crate::core::validate_hello(hello)?;
        let switch_credential = std::mem::take(&mut hello.switch_credential);
        self.control_sender()
            .send(message(Payload::Hello(Hello {
                switch_credential,
                ..hello.clone()
            })))
            .await?;
        match self.incoming_hello.take() {
            Some(hello) => Ok(*hello),
            None => self.take_near_hello().await,
        }
    }

    pub(super) async fn recv_auth(&self) -> Result<SessionMessage> {
        loop {
            let message = self.recv_control().await?;
            match message.payload {
                None => continue,
                Some(Payload::Close(_)) => return Err(Error::Closed),
                _ => return Ok(message),
            }
        }
    }

    /// Negotiates Hello and applies the shared host policy. Failed/abandoned PAKE attempts consume quota.
    pub async fn authenticate_host(
        &mut self,
        hello: Hello,
        policy: SharedAuthPolicy,
        delegate: &dyn HostDelegate,
    ) -> Result<SessionReady> {
        self.authenticate_host_with_cast(hello, policy, delegate, None)
            .await
    }

    /// Receives an ordinary viewer or a mutually negotiated cast on the same endpoint.
    pub async fn authenticate_host_with_cast(
        &mut self,
        mut hello: Hello,
        policy: SharedAuthPolicy,
        delegate: &dyn HostDelegate,
        cast: Option<&dyn super::CastReceiver>,
    ) -> Result<SessionReady> {
        if self.info.role != Role::Device || self.ready.is_some() {
            return Err(Error::Protocol("invalid authentication role or state"));
        }
        let mut guard = self.cancellation_guard();
        let result = tokio::time::timeout(
            Duration::from_secs(60),
            self.host_auth_inner(&mut hello, policy, delegate, cast),
        )
        .await
        .map_err(|_| Error::Timeout)
        .and_then(|result| result);
        guard.disarm();
        match result {
            Ok(ready) => {
                self.publish_ready(ready.clone());
                Ok(ready)
            }
            Err(error @ (Error::Closed | Error::Disconnected)) => {
                self.shutdown().await;
                Err(error)
            }
            Err(error) => {
                if let Error::Cast(status) = error {
                    self.refuse_cast(status).await;
                    return Err(error);
                }
                let status = auth_status(&error);
                let desktop_unavailable = match error {
                    Error::DesktopUnavailable(reason) => reason as i32,
                    _ => 0,
                };
                let _ = tokio::time::timeout(
                    Duration::from_secs(1),
                    self.control_sender()
                        .send_wait(message(Payload::AuthResult(AuthResult {
                            status: status as i32,
                            granted_permissions: Vec::new(),
                            desktop_unavailable,
                            not_permitted: matches!(error, Error::PermissionDenied),
                        }))),
                )
                .await;
                let _ = self.close(CloseReason::AuthFailed).await;
                self.shutdown().await;
                Err(error)
            }
        }
    }

    async fn host_auth_inner(
        &mut self,
        hello: &mut Hello,
        policy: SharedAuthPolicy,
        delegate: &dyn HostDelegate,
        cast: Option<&dyn super::CastReceiver>,
    ) -> Result<SessionReady> {
        if let TofuResult::Changed { cached } = self.info.tofu {
            return Err(Error::PeerKeyChanged {
                cached,
                presented: self.info.peer_identity,
            });
        }
        hello.cast = cast.is_some();
        let mut peer_hello = self.exchange_hello(hello).await?;
        if peer_hello.cast
            && let Some(cast) = cast
        {
            return self.receive_cast(&peer_hello, cast).await;
        }
        let second_screen = peer_hello.second_screen_setup.take().map(|setup| *setup);
        if let Some(setup) = &second_screen {
            if !hello.second_screen
                || !peer_hello.second_screen
                || !peer_hello.switch_credential.is_empty()
            {
                return Err(Error::Protocol("second screen was not negotiated"));
            }
            super::second_screen::validate_setup(setup, false)?;
            super::second_screen_media(hello);
            super::second_screen_media(&mut peer_hello);
        }
        let credential = zeroize::Zeroizing::new(std::mem::take(&mut peer_hello.switch_credential));
        if hello.recording_required && !peer_hello.recording_ready {
            return Err(Error::PermissionDenied);
        }
        let negotiated = negotiate_hello(Role::Device, hello, &peer_hello)?;
        let (requested, request) = if credential.is_empty() {
            requested_permissions(&peer_hello, &negotiated)?
        } else {
            (permissions(&peer_hello.requested_permissions)?, Vec::new())
        };
        if second_screen.is_some()
            && (requested.len() != 2
                || !super::SECOND_SCREEN_PERMISSIONS
                    .iter()
                    .all(|grant| requested.contains(grant)))
        {
            return Err(Error::PermissionDenied);
        }
        let windows_session_hint = if negotiated
            .features
            .contains(&kd_proto::v1::Feature::WindowsSessions)
        {
            peer_hello
                .windows_session_hint
                .as_ref()
                .map(super::WindowsSessionSelector::from_wire)
                .transpose()?
        } else {
            None
        };
        let result = if credential.is_empty() {
            let resumption = if second_screen.is_none() {
                delegate
                    .resume(&peer_hello.lost_session, &requested)
                    .await?
            } else {
                Resumption::Unavailable(CloseReason::Unspecified)
            };
            self.host_policy_auth(
                policy,
                delegate,
                &requested,
                &request,
                &peer_hello,
                windows_session_hint.clone(),
                resumption,
            )
            .await?
        } else {
            if credential.len() != 32
                || !switch_permissions(&requested)
                || !switch_media(&negotiated)
            {
                return Err(Error::Authentication(AuthStatus::InvalidCredentials));
            }
            delegate.redeem_switch_credential(self.info.peer_identity, &credential)?;
            AuthResult {
                status: AuthStatus::Success as i32,
                granted_permissions: SWITCH_PERMISSIONS.iter().map(|p| *p as i32).collect(),
                ..Default::default()
            }
        };
        let grants = permissions(&result.granted_permissions)?;
        self.control_sender()
            .send_wait(message(Payload::AuthResult(result)))
            .await?;
        Ok(SessionReady {
            peer_platform: kd_proto::v1::Platform::try_from(peer_hello.platform)
                .unwrap_or_default(),
            peer_display_name: self.peer_display_name(&peer_hello),
            peer_participant_platform: if peer_hello.participant_is_cli {
                kd_proto::v1::Platform::Cli
            } else {
                peer_hello.platform()
            },
            peer_elevation_mode: peer_hello.elevation_mode(),
            session_health: hello.session_health && peer_hello.session_health,
            match_window_takeover: hello.match_window_takeover && peer_hello.match_window_takeover,
            permissions: grants,
            requested_permissions: requested,
            recording_required: hello.recording_required,
            video_codecs: video_codecs(&peer_hello, hello, &negotiated),
            negotiated,
            cast: None,
            second_screen_control: hello.second_screen
                && peer_hello.second_screen
                && (second_screen.is_some() || hello.second_screen_companion),
            second_screen,
            peer_second_screen_companion: false,
            windows_session_hint,
        })
    }

    #[allow(clippy::too_many_arguments)]
    async fn host_policy_auth(
        &self,
        policy: SharedAuthPolicy,
        delegate: &dyn HostDelegate,
        requested: &[Permission],
        raw_permissions: &[i32],
        hello: &Hello,
        windows_session_hint: Option<super::WindowsSessionSelector>,
        resumption: Resumption,
    ) -> Result<AuthResult> {
        let (mut auth, mut challenge) = match resumption {
            Resumption::Unavailable(_) => {
                HostAuth::begin(self.auth_context(), policy.clone(), raw_permissions)?
            }
            _ => HostAuth::resume(self.auth_context(), policy.clone(), raw_permissions)?,
        };
        challenge.lost_session_end = match &resumption {
            Resumption::Granted(_) | Resumption::Unavailable(CloseReason::Unspecified) => None,
            Resumption::Unavailable(reason) => Some(Close {
                reason: *reason as i32,
                ..Default::default()
            }),
            Resumption::Refused(end) => Some(end.clone()),
        };
        let sender = self.control_sender();
        sender
            .send(message(Payload::AuthChallenge(challenge)))
            .await?;
        match resumption {
            Resumption::Granted(grants) => return auth.complete(ApprovalDecision::Allow(grants)),
            Resumption::Refused(_) => return auth.complete(ApprovalDecision::Deny),
            Resumption::Unavailable(_) => {}
        }
        if auth.needs_password() {
            match self.recv_auth().await?.payload {
                Some(Payload::AuthChoice(choice))
                    if choice.method == AuthMethod::LocalApproval as i32 =>
                {
                    auth.choose_local_approval()?
                }
                Some(Payload::AuthPake(pake)) => {
                    let (response, confirm) = auth.receive_pake(&pake, monotonic_time())?;
                    sender.send(message(Payload::AuthPake(response))).await?;
                    sender.send(message(Payload::AuthConfirm(confirm))).await?;
                    let Some(Payload::AuthConfirm(confirm)) = self.recv_auth().await?.payload
                    else {
                        return Err(Error::Protocol("expected PAKE confirmation"));
                    };
                    if auth.receive_confirm(&confirm)? {
                        delegate.one_time_password_used().await;
                    }
                }
                _ => return Err(Error::Protocol("expected PAKE or authentication choice")),
            }
        }
        let decision = if auth.needs_approval() {
            let timeout = policy
                .lock()
                .expect("policy lock poisoned")
                .approval_timeout
                .min(Duration::from_secs(45));
            let request = ApprovalRequest {
                controller_name: self.peer_display_name(hello),
                controller_platform: hello.platform(),
                controller_id: self.info.peer.id.clone(),
                fingerprint: self.info.peer_identity.fingerprint(),
                sas: self.info.sas.clone(),
                requested_permissions: requested.to_vec(),
                password_kind: auth.authenticated_password_kind(),
                fixed_password_set_at: auth.fixed_password_set_at(),
                windows_session_hint,
            };
            if delegate.requires_confirmation(&request) {
                if hello.unattended_only {
                    return Err(Error::Authentication(AuthStatus::Denied));
                }
                sender
                    .send(message(Payload::AuthApprovalPending(AuthApprovalPending {
                        timeout_seconds: timeout.as_secs().max(1) as u32,
                    })))
                    .await?;
            }
            tokio::select! {
                biased;
                control = self.recv_auth() => {
                    control?;
                    return Err(Error::Protocol("unexpected message during local approval"));
                }
                // Path recovery only becomes available after authentication.
                _ = self.physical_link_closed() => return Err(Error::Disconnected),
                decision = tokio::time::timeout(timeout, delegate.approve(request)) => {
                    decision.map_err(|_| Error::Authentication(AuthStatus::TimedOut))?
                }
            }
        } else {
            ApprovalDecision::Allow(requested.to_vec())
        };
        auth.complete(decision)
    }

    /// Confirms cached key changes through the viewer UI before authentication or cache replacement.
    pub async fn authenticate_viewer(
        &mut self,
        mut hello: Hello,
        delegate: &dyn ViewerDelegate,
        known_peers: &mut impl KnownPeers,
    ) -> Result<SessionReady> {
        if self.info.role != Role::Controller || self.ready.is_some() {
            return Err(Error::Protocol("invalid authentication role or state"));
        }
        if let Some(options) = super::video_timing::options() {
            hello.video_timing = true;
            hello.video_decode_feedback &= !options.disable_decode_feedback;
        }
        let mut guard = self.cancellation_guard();
        let mut lost_session_end = None;
        let result = tokio::time::timeout(Duration::from_secs(60), async {
            delegate.show_sas(&self.info).await;
            if matches!(self.info.tofu, TofuResult::Changed { .. }) {
                let approved = delegate.confirm_peer_key_changed(&self.info).await;
                self.confirm_peer_key(approved, known_peers)?;
            }
            self.viewer_auth_inner(&mut hello, delegate, &mut lost_session_end)
                .await
        })
        .await
        .map_err(|_| Error::Timeout)
        .and_then(|result| result)
        .map_err(|error| match (error, lost_session_end) {
            (
                Error::Authentication(AuthStatus::Denied | AuthStatus::InvalidCredentials),
                Some(end),
            ) => Error::SessionNotResumable(end),
            (error, _) => error,
        });
        guard.disarm();
        match result {
            Ok(ready) => {
                self.publish_ready(ready.clone());
                Ok(ready)
            }
            Err(error) => {
                let _ = self.close(CloseReason::AuthFailed).await;
                self.shutdown().await;
                Err(error)
            }
        }
    }

    async fn viewer_auth_inner(
        &mut self,
        hello: &mut Hello,
        delegate: &dyn ViewerDelegate,
        lost_session_end: &mut Option<Close>,
    ) -> Result<SessionReady> {
        let switch_auth = !hello.switch_credential.is_empty();
        let peer_hello = self.exchange_hello(hello).await?;
        let second_screen = hello.second_screen_setup.as_deref().cloned();
        if second_screen.is_some()
            && peer_hello
                .near
                .as_ref()
                .is_some_and(|near| near.status() == kd_proto::v1::NearStatus::AppClosed)
        {
            return Err(Error::SecondScreen(
                kd_proto::v1::SecondScreenStatus::AppClosed,
            ));
        }
        if second_screen.is_some() && !(hello.second_screen && peer_hello.second_screen) {
            return Err(Error::SecondScreen(
                kd_proto::v1::SecondScreenStatus::Unsupported,
            ));
        }
        if peer_hello.recording_required && !hello.recording_ready {
            return Err(Error::PermissionDenied);
        }
        let negotiated = negotiate_hello(Role::Controller, hello, &peer_hello)?;
        if switch_auth {
            let Some(Payload::AuthResult(result)) = self.recv_auth().await?.payload else {
                return Err(Error::Authentication(AuthStatus::UnsupportedMethod));
            };
            let status = AuthStatus::try_from(result.status).unwrap_or(AuthStatus::Denied);
            if status != AuthStatus::Success {
                return Err(auth_rejection(&result, status));
            }
            let grants = permissions(&result.granted_permissions)?;
            if !switch_permissions(&grants) || !switch_media(&negotiated) {
                return Err(Error::PermissionDenied);
            }
            return Ok(SessionReady {
                peer_platform: kd_proto::v1::Platform::try_from(peer_hello.platform)
                    .unwrap_or_default(),
                peer_display_name: self.peer_display_name(&peer_hello),
                peer_participant_platform: if peer_hello.participant_is_cli {
                    kd_proto::v1::Platform::Cli
                } else {
                    peer_hello.platform()
                },
                peer_elevation_mode: peer_hello.elevation_mode(),
                session_health: hello.session_health && peer_hello.session_health,
                match_window_takeover: hello.match_window_takeover
                    && peer_hello.match_window_takeover,
                requested_permissions: SWITCH_PERMISSIONS.to_vec(),
                recording_required: peer_hello.recording_required,
                permissions: grants,
                video_codecs: video_codecs(hello, &peer_hello, &negotiated),
                negotiated,
                cast: None,
                second_screen: None,
                second_screen_control: false,
                peer_second_screen_companion: false,
                windows_session_hint: None,
            });
        }
        let (requested, request) = requested_permissions(hello, &negotiated)?;
        let challenge = match self.recv_auth().await?.payload {
            Some(Payload::AuthChallenge(challenge)) => challenge,
            Some(Payload::AuthResult(result)) => {
                let status = AuthStatus::try_from(result.status).unwrap_or(AuthStatus::Denied);
                return Err(auth_rejection(&result, status));
            }
            _ => return Err(Error::Protocol("expected authentication challenge")),
        };
        lost_session_end.clone_from(&challenge.lost_session_end);
        let offered = ViewerAuth::password_options(&challenge)?;
        let password = if offered.is_empty() {
            None
        } else {
            delegate.password(&offered).await
        };
        let sender = self.control_sender();
        let (mut auth, pake) = if !offered.is_empty()
            && password.is_none()
            && !challenge.require_all
            && challenge
                .methods
                .contains(&(AuthMethod::LocalApproval as i32))
        {
            let auth = ViewerAuth::local_approval(&challenge, &request)?;
            sender
                .send(message(Payload::AuthChoice(AuthChoice {
                    method: AuthMethod::LocalApproval as i32,
                })))
                .await?;
            (auth, None)
        } else {
            ViewerAuth::begin(self.auth_context(), &challenge, password, &request)?
        };
        if let Some(pake) = pake {
            // From here on a refusal is about the password.
            *lost_session_end = None;
            sender.send(message(Payload::AuthPake(pake))).await?;
        }
        loop {
            match self.recv_auth().await?.payload {
                Some(Payload::AuthPake(pake)) => {
                    sender
                        .send(message(Payload::AuthConfirm(auth.receive_pake(&pake)?)))
                        .await?
                }
                Some(Payload::AuthConfirm(confirm)) => auth.receive_confirm(&confirm)?,
                Some(Payload::AuthApprovalPending(pending)) if pending.timeout_seconds <= 45 => {
                    if hello.unattended_only {
                        return Err(Error::Authentication(AuthStatus::Denied));
                    }
                    delegate
                        .waiting_approval(Duration::from_secs(u64::from(pending.timeout_seconds)))
                        .await;
                }
                Some(Payload::AuthResult(result)) => {
                    return Ok(SessionReady {
                        peer_platform: kd_proto::v1::Platform::try_from(peer_hello.platform)
                            .unwrap_or_default(),
                        peer_display_name: self.peer_display_name(&peer_hello),
                        peer_participant_platform: if peer_hello.participant_is_cli {
                            kd_proto::v1::Platform::Cli
                        } else {
                            peer_hello.platform()
                        },
                        peer_elevation_mode: peer_hello.elevation_mode(),
                        session_health: hello.session_health && peer_hello.session_health,
                        match_window_takeover: hello.match_window_takeover
                            && peer_hello.match_window_takeover,
                        requested_permissions: requested,
                        recording_required: peer_hello.recording_required,
                        permissions: auth.finish(&result)?,
                        video_codecs: video_codecs(hello, &peer_hello, &negotiated),
                        negotiated,
                        cast: None,
                        second_screen_control: hello.second_screen
                            && peer_hello.second_screen
                            && (second_screen.is_some() || peer_hello.second_screen_companion),
                        peer_second_screen_companion: second_screen.is_none()
                            && hello.second_screen
                            && peer_hello.second_screen
                            && peer_hello.second_screen_companion,
                        second_screen,
                        windows_session_hint: None,
                    });
                }
                _ => return Err(Error::Protocol("unexpected authentication message")),
            }
        }
    }
}

fn auth_status(error: &Error) -> AuthStatus {
    match error {
        Error::Authentication(status) => *status,
        Error::DesktopUnavailable(_) | Error::PermissionDenied => AuthStatus::Denied,
        Error::Crypto(kd_crypto::Error::RateLimited) => AuthStatus::RateLimited,
        Error::Timeout => AuthStatus::TimedOut,
        _ => AuthStatus::InvalidCredentials,
    }
}
