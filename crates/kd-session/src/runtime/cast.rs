use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_crypto::PasswordVerifier;
use kd_proto::v1::{
    self as wire, AuthApprovalPending, AuthResult, AuthStatus, CastRequest, CastResult, CastScreen,
    CastSourceKind, CastStatus, ChannelKind, CloseReason, Feature, Hello, PasswordKind, Permission,
    session_message::Payload,
};
use tokio::sync::watch;
use zeroize::Zeroizing;

use super::{SecureSession, SessionReady, auth::monotonic_time, media, message};
use crate::{
    Error, Result, Role,
    core::{
        AuthPolicy, HostAuth, Password, SharedAuthPolicy, ViewerAuth, negotiate_hello, permissions,
    },
};

mod video;
pub use video::{CastVideo, CastVideoInput, CastVideoSource};

const APPROVAL_TIMEOUT: Duration = Duration::from_secs(30);

/// Metadata retained by both sides after accepting a cast.
#[derive(Clone, Debug)]
pub struct CastSession {
    /// The source and requested media directions.
    pub request: CastRequest,
    /// Physical characteristics of the receiving display.
    pub screen: CastScreen,
}

/// A receiver's initial authorization decision.
pub enum CastAuthorization {
    /// Verify the optional sender code against the current receiving window.
    Code(Arc<CastCodes>),
    /// The authenticated device is allowed by local trust settings.
    Trusted,
    /// A person must confirm on the receiving device.
    Confirm,
}

/// Local admission and display information for a receiving device.
#[async_trait::async_trait(?Send)]
pub trait CastReceiver {
    /// Determines which authorization factor is required.
    fn authorize(&self, request: &CastRequest) -> Result<CastAuthorization>;
    /// Shows the local consent request, including whether it replaces an active cast.
    async fn confirm(&self, request: &CastRequest) -> Result<bool>;
    /// Claims the single receiving slot. A raced auto-accept returns Busy and prompts again.
    async fn accept(&self, can_replace: bool) -> Result<CastScreen>;
}

struct CodeRecord {
    generation: [u8; 16],
    code: Zeroizing<String>,
    policy: SharedAuthPolicy,
    failures: u8,
}

/// Memory-only receiving code. The verifier is shared across in-flight attempts.
pub struct CastCodes {
    current: Mutex<Option<CodeRecord>>,
    limiter: Mutex<kd_crypto::AttemptLimiter>,
    changed: watch::Sender<()>,
}

impl Default for CastCodes {
    fn default() -> Self {
        Self {
            current: Mutex::new(None),
            limiter: Mutex::new(kd_crypto::AttemptLimiter::new()),
            changed: watch::channel(()).0,
        }
    }
}

impl CastCodes {
    /// Generates a code on enable and invalidates all outstanding proofs on disable.
    pub fn set_enabled(&self, enabled: bool) -> Result<()> {
        let mut current = self.current.lock().expect("cast code poisoned");
        if enabled == current.is_some() {
            return Ok(());
        }
        *current = if enabled { Some(new_code(None)?) } else { None };
        self.notify();
        Ok(())
    }

    /// Current code and its opaque generation for a scanned invite.
    pub fn current(&self) -> Option<(Zeroizing<String>, [u8; 16])> {
        self.current
            .lock()
            .expect("cast code poisoned")
            .as_ref()
            .map(|record| (record.code.clone(), record.generation))
    }

    /// Watches changes without retaining secret copies in the watch channel.
    pub fn changes(&self) -> watch::Receiver<()> {
        self.changed.subscribe()
    }

    /// Wakes the consumer when other receiving state changes.
    pub fn notify(&self) {
        self.changed.send_replace(());
    }

    fn proof(&self, requested: &[u8]) -> Result<CodeProof<'_>> {
        let current = self.current.lock().expect("cast code poisoned");
        let record = current
            .as_ref()
            .ok_or(Error::Cast(CastStatus::CodeExpired))?;
        if !requested.is_empty() && requested != record.generation {
            return Err(Error::Cast(CastStatus::CodeExpired));
        }
        Ok(CodeProof {
            codes: self,
            generation: record.generation,
            policy: record.policy.clone(),
            admitted: false,
        })
    }

    fn valid(&self, generation: [u8; 16]) -> bool {
        self.current
            .lock()
            .expect("cast code poisoned")
            .as_ref()
            .is_some_and(|record| record.generation == generation)
    }

    fn finish(&self, generation: [u8; 16], verified: bool) -> Result<()> {
        let mut current = self.current.lock().expect("cast code poisoned");
        let record = current
            .as_mut()
            .filter(|record| record.generation == generation)
            .ok_or(Error::Cast(CastStatus::CodeExpired))?;
        if !verified {
            record.failures += 1;
        }
        if verified || record.failures >= 5 {
            let old = current.take().expect("current code");
            let next = new_code(Some(old.code.as_str()));
            *current = next.map(Some).inspect_err(|_| self.notify())?;
            self.notify();
        }
        Ok(())
    }
}

fn new_code(previous: Option<&str>) -> Result<CodeRecord> {
    let mut generation = [0_u8; 16];
    getrandom::getrandom(&mut generation).map_err(|_| kd_crypto::Error::RandomUnavailable)?;
    let code = loop {
        let mut digits = Zeroizing::new(Vec::with_capacity(6));
        while digits.len() < 6 {
            let mut random = Zeroizing::new([0_u8; 8]);
            getrandom::getrandom(random.as_mut())
                .map_err(|_| kd_crypto::Error::RandomUnavailable)?;
            let remaining = 6 - digits.len();
            digits.extend(
                random
                    .iter()
                    .filter(|byte| **byte < 250)
                    .take(remaining)
                    .map(|byte| b'0' + byte % 10),
            );
        }
        let code =
            Zeroizing::new(String::from_utf8(std::mem::take(&mut *digits)).expect("ASCII digits"));
        if Some(code.as_str()) != previous {
            break code;
        }
    };
    let verifier = PasswordVerifier::new(code.as_bytes())?;
    Ok(CodeRecord {
        generation,
        code,
        policy: Arc::new(Mutex::new(AuthPolicy {
            one_time_password: Some(verifier),
            require_local_approval: false,
            ..Default::default()
        })),
        failures: 0,
    })
}

struct CodeProof<'a> {
    codes: &'a CastCodes,
    generation: [u8; 16],
    policy: SharedAuthPolicy,
    admitted: bool,
}

impl CodeProof<'_> {
    fn finish(&mut self, verified: bool) -> Result<()> {
        self.admitted = false;
        self.codes.finish(self.generation, verified)
    }
}

impl Drop for CodeProof<'_> {
    fn drop(&mut self) {
        if self.admitted {
            let _ = self.finish(false);
        }
    }
}

fn validate_request(request: &CastRequest) -> Result<()> {
    let second_screen = request.second_screen.is_some();
    if let Some(setup) = &request.second_screen {
        super::second_screen::validate_setup(setup, true)
            .map_err(|_| Error::Cast(CastStatus::Unsupported))?;
        if request.source_kind() != CastSourceKind::Display
            || request.with_audio
            || !request.allow_control
            || request.display_id.is_some()
            || (!setup.parent_token.is_empty() && request.with_code)
        {
            return Err(Error::Cast(CastStatus::Unsupported));
        }
    }
    let source_valid = second_screen
        || match request.source_kind() {
            CastSourceKind::Display => request.display_id.as_ref().is_some_and(|id| {
                !id.is_empty() && id.len() <= 128 && !id.chars().any(char::is_control)
            }),
            CastSourceKind::Window => request.display_id.is_none(),
            CastSourceKind::Unspecified => false,
        };
    if !source_valid
        || request.source_name.is_empty()
        || request.source_name.len() > 256
        || request.source_name.chars().any(char::is_control)
        || !(request.code_generation.is_empty()
            || request.with_code && request.code_generation.len() == 16)
    {
        return Err(Error::Cast(CastStatus::Unsupported));
    }
    Ok(())
}

/// Validates dimensions supplied by the receiver.
pub fn validate_cast_screen(screen: &CastScreen) -> Result<()> {
    if screen.pixel_width == 0
        || screen.pixel_height == 0
        || screen.pixel_width > 32768
        || screen.pixel_height > 32768
        || !screen.scale.is_finite()
        || !(0.25..=16.0).contains(&screen.scale)
        || !screen.refresh_hz.is_finite()
        || !(0.0..=1000.0).contains(&screen.refresh_hz)
        || screen.platform() == wire::Platform::Unspecified
    {
        return Err(Error::Cast(CastStatus::Unsupported));
    }
    Ok(())
}

fn cast_media(hello: &mut Hello) {
    if let Some(caps) = &mut hello.capabilities {
        caps.channels.retain(|&value| {
            matches!(
                ChannelKind::try_from(value),
                Ok(ChannelKind::Control
                    | ChannelKind::Video
                    | ChannelKind::Input
                    | ChannelKind::Audio)
            )
        });
        caps.features
            .retain(|&value| value == Feature::TextInput as i32);
    }
    hello.video_timing = false;
    hello.video_decode_feedback &= hello.mobile_display_latency;
    hello.relative_mouse = false;
    hello.game_mode = hello.mobile_display_latency;
}

fn cast_ready(
    session: &SecureSession,
    local: &Hello,
    mut peer: Hello,
    role: Role,
    request: CastRequest,
    screen: CastScreen,
) -> Result<SessionReady> {
    validate_cast_screen(&screen)?;
    // Fetch only the fields allowed in a cast, including when the peer advertised
    // capabilities that are used by ordinary remote control.
    let peer_name = session.peer_display_name(&peer);
    let platform = peer.platform();
    let capabilities = peer.capabilities.take();
    let mut peer = Hello {
        protocol_version: peer.protocol_version,
        platform: peer.platform,
        capabilities,
        session_health: peer.session_health,
        video_timing: peer.video_timing,
        video_decode_feedback: peer.video_decode_feedback,
        game_mode: peer.game_mode,
        second_screen: peer.second_screen,
        second_screen_pen: peer.second_screen_pen,
        mobile_display_latency: peer.mobile_display_latency,
        ..Default::default()
    };
    let second_screen = request.second_screen.is_some();
    if second_screen {
        super::second_screen_media(&mut peer);
    } else {
        cast_media(&mut peer);
    }
    if !second_screen
        && !matches!(
            match role {
                Role::Controller => local.platform(),
                Role::Device => peer.platform(),
            },
            wire::Platform::Android | wire::Platform::Ios
        )
    {
        peer.game_mode = false;
        peer.video_decode_feedback = false;
    }
    let negotiated = negotiate_hello(role, local, &peer)?;
    if negotiated.codec.is_none() || !negotiated.channels.contains(&ChannelKind::Video) {
        return Err(Error::Cast(CastStatus::Unsupported));
    }
    if second_screen && !negotiated.channels.contains(&ChannelKind::Input) {
        return Err(Error::Cast(CastStatus::Unsupported));
    }
    let mut permissions = vec![Permission::View];
    if request.allow_control && negotiated.channels.contains(&ChannelKind::Input) {
        permissions.push(Permission::Input);
    }
    if request.with_audio && negotiated.channels.contains(&ChannelKind::Audio) {
        permissions.push(Permission::Audio);
    }
    Ok(SessionReady {
        requested_permissions: permissions.clone(),
        permissions,
        peer_platform: platform,
        peer_display_name: peer_name,
        peer_participant_platform: platform,
        peer_elevation_mode: wire::ElevationMode::Unavailable,
        session_health: local.session_health && peer.session_health,
        match_window_takeover: false,
        recording_required: false,
        // A cast keeps one common codec per source for its lifetime.
        video_codecs: negotiated.codec.into_iter().collect(),
        negotiated,
        cast: Some(CastSession { request, screen }),
        second_screen: None,
        second_screen_control: second_screen,
        peer_second_screen_companion: false,
        windows_session_hint: None,
    })
}

impl SecureSession {
    /// Starts a cast after path selection, reporting its SAS if local approval is required.
    pub async fn authenticate_cast_sender(
        &mut self,
        mut hello: Hello,
        mut request: CastRequest,
        code: Option<&str>,
        waiting: impl Fn(&str),
    ) -> Result<SessionReady> {
        if self.info().role != Role::Controller || self.ready().is_some() {
            return Err(Error::Protocol("invalid cast initiator state"));
        }
        if let kd_crypto::TofuResult::Changed { cached } = self.info().tofu {
            return Err(Error::PeerKeyChanged {
                cached,
                presented: self.info().peer_identity,
            });
        }
        validate_request(&request)?;
        request.cast_replaced_close = true;
        hello.cast = true;
        hello.second_screen = request.second_screen.is_some();
        if hello.second_screen {
            super::second_screen_media(&mut hello);
        } else {
            cast_media(&mut hello);
        }
        let mut guard = self.cancellation_guard();
        let mut prompted = false;
        let result = tokio::time::timeout(Duration::from_secs(60), async {
            let peer_hello = self.exchange_hello(&mut hello).await?;
            match peer_hello
                .near
                .as_ref()
                .map_or(wire::NearStatus::Unspecified, |near| near.status())
            {
                wire::NearStatus::AppClosed => return Err(Error::Cast(CastStatus::AppClosed)),
                wire::NearStatus::PolicyDenied => {
                    return Err(Error::Cast(CastStatus::PolicyDenied));
                }
                wire::NearStatus::Unspecified => {}
            }
            if !peer_hello.cast || hello.second_screen && !peer_hello.second_screen {
                return Err(Error::Cast(CastStatus::Unsupported));
            }
            let sender = self.control_sender();
            sender
                .send(message(Payload::CastRequest(request.clone())))
                .await?;
            let mut auth = None;
            let mut wrong_code = false;
            loop {
                match self.recv_auth().await?.payload {
                    Some(Payload::AuthChallenge(challenge)) if auth.is_none() && !prompted => {
                        let code = code.ok_or(Error::Cast(CastStatus::CodeExpired))?;
                        if ViewerAuth::password_options(&challenge)? != [PasswordKind::OneTime] {
                            return Err(Error::Protocol("invalid cast challenge"));
                        }
                        let context = self.auth_context();
                        let password =
                            Password::new(PasswordKind::OneTime, code.as_bytes().to_vec());
                        let (state, proof) = tokio::task::spawn_blocking(move || {
                            ViewerAuth::begin(context, &challenge, Some(password), &[])
                        })
                        .await
                        .map_err(|_| Error::Closed)??;
                        auth = Some(state);
                        let proof = proof.ok_or(Error::Protocol("missing cast PAKE request"))?;
                        sender.send(message(Payload::AuthPake(proof))).await?;
                    }
                    Some(Payload::AuthPake(pake)) => {
                        let auth = auth
                            .as_mut()
                            .ok_or(Error::Protocol("unexpected cast PAKE"))?;
                        let confirm = auth.receive_pake(&pake)?;
                        sender.send(message(Payload::AuthConfirm(confirm))).await?;
                    }
                    Some(Payload::AuthConfirm(confirm)) => {
                        let auth = auth
                            .as_mut()
                            .ok_or(Error::Protocol("unexpected cast confirmation"))?;
                        wrong_code = auth.receive_confirm(&confirm).is_err();
                    }
                    Some(Payload::AuthApprovalPending(pending))
                        if !prompted && (1..=45).contains(&pending.timeout_seconds) =>
                    {
                        prompted = true;
                        waiting(&self.info().sas);
                    }
                    Some(Payload::CastResult(result)) => {
                        let status = result.status();
                        if status != CastStatus::Accepted {
                            return Err(Error::Cast(status));
                        }
                        if wrong_code {
                            return Err(Error::Cast(CastStatus::CodeWrong));
                        }
                        if let Some(auth) = auth {
                            auth.finish(&AuthResult {
                                status: AuthStatus::Success as i32,
                                ..Default::default()
                            })?;
                        } else if code.is_some() && !prompted {
                            return Err(Error::Protocol("cast code was not verified"));
                        }
                        let screen = result
                            .screen
                            .ok_or(Error::Protocol("missing cast screen"))?;
                        let peer = Hello {
                            protocol_version: kd_proto::PROTOCOL_VERSION,
                            platform: screen.platform,
                            session_health: true,
                            video_timing: result.second_screen_game_mode,
                            game_mode: result.second_screen_game_mode,
                            video_decode_feedback: result.mobile_display_latency,
                            mobile_display_latency: result.mobile_display_latency,
                            second_screen: request.second_screen.is_some(),
                            second_screen_pen: result.second_screen_pen,
                            capabilities: result.viewer,
                            ..Default::default()
                        };
                        let ready = cast_ready(self, &hello, peer, Role::Device, request, screen)?;
                        if permissions(&result.granted_permissions)? != ready.permissions {
                            return Err(Error::Protocol("invalid cast grants"));
                        }
                        return Ok(ready);
                    }
                    _ => return Err(Error::Protocol("unexpected cast message")),
                }
            }
        })
        .await
        .map_err(|_| Error::Cast(CastStatus::Unreachable))
        .and_then(|result| result);
        guard.disarm();
        match result {
            Ok(ready) => {
                self.publish_ready(ready.clone());
                Ok(ready)
            }
            Err(error) => {
                let peer_close = self
                    .peer_close()
                    .borrow()
                    .as_ref()
                    .map(|close| close.reason());
                let _ = self.close(CloseReason::AuthFailed).await;
                self.shutdown().await;
                Err(cast_auth_error(
                    error,
                    peer_close,
                    code.is_some() && !prompted,
                ))
            }
        }
    }

    /// Reads a cast request after Hello, before choosing the interactive owner.
    #[doc(hidden)]
    pub async fn take_near_cast_request(&self) -> Result<CastRequest> {
        let Some(Payload::CastRequest(request)) = self.recv_auth().await?.payload else {
            return Err(Error::Cast(CastStatus::Unsupported));
        };
        validate_request(&request)?;
        Ok(request)
    }

    pub(super) async fn receive_cast(
        &self,
        peer: &Hello,
        delegate: &dyn CastReceiver,
    ) -> Result<SessionReady> {
        let request = self.take_near_cast_request().await?;
        let second_screen = request.second_screen.is_some();
        if second_screen && !peer.second_screen {
            return Err(Error::Cast(CastStatus::Unsupported));
        }
        let mut viewer = media::viewer_hello(&[Permission::View]);
        viewer.second_screen = second_screen;
        if second_screen {
            super::second_screen_media(&mut viewer);
        } else {
            cast_media(&mut viewer);
        }
        if cfg!(any(target_os = "android", target_os = "ios"))
            && let Some(caps) = &mut viewer.capabilities
        {
            caps.codecs.retain(|&codec| {
                matches!(
                    wire::Codec::try_from(codec),
                    Ok(wire::Codec::H264 | wire::Codec::Vp9 | wire::Codec::Vp8)
                )
            });
        }
        // The first viewer selects from the sender's order. Later viewers
        // receive the one codec already used by the shared producer.
        if let (Some(sender), Some(viewer)) = (&peer.capabilities, &mut viewer.capabilities) {
            let available = std::mem::take(&mut viewer.codecs);
            viewer.codecs = sender
                .codecs
                .iter()
                .copied()
                .filter(|codec| available.contains(codec))
                .collect();
        }
        if negotiate_hello(Role::Controller, &viewer, peer)?
            .codec
            .is_none()
        {
            return Err(Error::Cast(CastStatus::Unsupported));
        }
        let authorization = delegate.authorize(&request)?;
        if let CastAuthorization::Code(codes) = &authorization {
            self.verify_cast_code(codes, &request.code_generation)
                .await?;
        }
        let screen = if matches!(authorization, CastAuthorization::Confirm) {
            self.confirm_cast(delegate, &request).await?;
            delegate.accept(true).await?
        } else {
            match delegate.accept(false).await {
                Err(Error::Cast(CastStatus::Busy)) => {
                    self.confirm_cast(delegate, &request).await?;
                    delegate.accept(true).await?
                }
                result => result?,
            }
        };
        let ready = cast_ready(
            self,
            &viewer,
            peer.clone(),
            Role::Controller,
            request,
            screen,
        )?;
        self.control_sender()
            .send_wait(message(Payload::CastResult(CastResult {
                status: CastStatus::Accepted as i32,
                second_screen_game_mode: second_screen && viewer.game_mode,
                second_screen_pen: second_screen && viewer.second_screen_pen,
                mobile_display_latency: viewer.mobile_display_latency,
                screen: Some(screen),
                viewer: viewer.capabilities,
                granted_permissions: ready
                    .permissions
                    .iter()
                    .map(|value| *value as i32)
                    .collect(),
            })))
            .await?;
        Ok(ready)
    }

    async fn confirm_cast(&self, delegate: &dyn CastReceiver, request: &CastRequest) -> Result<()> {
        self.control_sender()
            .send(message(Payload::AuthApprovalPending(AuthApprovalPending {
                timeout_seconds: APPROVAL_TIMEOUT.as_secs() as u32,
            })))
            .await?;
        tokio::select! {
            control = self.recv_auth() => {
                control?;
                return Err(Error::Protocol("unexpected message during cast approval"));
            }
            _ = self.physical_link_closed() => return Err(Error::Disconnected),
            decision = tokio::time::timeout(APPROVAL_TIMEOUT, delegate.confirm(request)) => {
                if !decision.unwrap_or(Ok(false))? {
                    return Err(Error::Cast(CastStatus::Rejected));
                }
            }
        }
        Ok(())
    }

    async fn verify_cast_code(&self, codes: &CastCodes, generation: &[u8]) -> Result<()> {
        let mut proof = codes.proof(generation)?;
        let (mut auth, challenge) =
            HostAuth::begin(self.auth_context(), proof.policy.clone(), &[])?;
        let sender = self.control_sender();
        sender
            .send(message(Payload::AuthChallenge(challenge)))
            .await?;
        let Some(Payload::AuthPake(pake)) = self.recv_auth().await?.payload else {
            return Err(Error::Cast(CastStatus::CodeWrong));
        };
        if !codes.valid(proof.generation) {
            return Err(Error::Cast(CastStatus::CodeExpired));
        }
        if codes
            .limiter
            .lock()
            .expect("cast quota poisoned")
            .check_and_record(self.info().peer_identity, monotonic_time())
            .is_err()
        {
            return Err(Error::Cast(CastStatus::Busy));
        }
        proof.admitted = true;
        let (pake, confirm) = match auth.receive_pake(&pake, monotonic_time()) {
            Ok(proof) => proof,
            Err(Error::Crypto(kd_crypto::Error::RateLimited)) => {
                proof.admitted = false;
                return Err(Error::Cast(CastStatus::Busy));
            }
            Err(_) => {
                proof.finish(false)?;
                return Err(Error::Cast(CastStatus::CodeWrong));
            }
        };
        sender.send(message(Payload::AuthPake(pake))).await?;
        sender.send(message(Payload::AuthConfirm(confirm))).await?;
        let Some(Payload::AuthConfirm(confirm)) = self.recv_auth().await?.payload else {
            return Err(Error::Cast(CastStatus::CodeWrong));
        };
        if !codes.valid(proof.generation) {
            return Err(Error::Cast(CastStatus::CodeExpired));
        }
        let verified = auth.receive_confirm(&confirm).unwrap_or(false);
        proof.finish(verified)?;
        if !verified {
            return Err(Error::Cast(CastStatus::CodeWrong));
        }
        Ok(())
    }

    /// Ends a cast before feature authentication and returns the service's refusal.
    #[doc(hidden)]
    pub async fn refuse_cast(&self, status: CastStatus) {
        let _ = tokio::time::timeout(
            Duration::from_secs(1),
            self.control_sender()
                .send_wait(message(Payload::CastResult(CastResult {
                    status: status as i32,
                    ..Default::default()
                }))),
        )
        .await;
        let _ = self.close(CloseReason::AuthFailed).await;
        self.shutdown().await;
    }
}

fn cast_auth_error(error: Error, close: Option<CloseReason>, used_code: bool) -> Error {
    match (error, close) {
        (_, Some(CloseReason::EndedByPolicy | CloseReason::PermissionDenied)) => {
            Error::Cast(CastStatus::PolicyDenied)
        }
        (error @ Error::Cast(_), _) => error,
        (_, Some(CloseReason::AuthFailed)) if used_code => Error::Cast(CastStatus::CodeWrong),
        (_, Some(CloseReason::AuthFailed)) => Error::Authentication(AuthStatus::InvalidCredentials),
        (error, _) => error,
    }
}

#[cfg(test)]
#[test]
fn cast_start_keeps_explicit_statuses_and_reads_authenticated_close_reasons() {
    for status in [CastStatus::CodeExpired, CastStatus::Rejected] {
        assert!(matches!(
            cast_auth_error(Error::Cast(status), Some(CloseReason::AuthFailed), true),
            Error::Cast(reported) if reported == status
        ));
    }
    assert!(matches!(
        cast_auth_error(Error::Closed, Some(CloseReason::AuthFailed), true),
        Error::Cast(CastStatus::CodeWrong)
    ));
    assert!(matches!(
        cast_auth_error(Error::Closed, Some(CloseReason::AuthFailed), false),
        Error::Authentication(AuthStatus::InvalidCredentials)
    ));
    assert!(matches!(
        cast_auth_error(Error::Disconnected, None, true),
        Error::Disconnected
    ));
}
