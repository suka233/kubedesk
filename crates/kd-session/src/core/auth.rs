use std::{
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime},
};

use kd_crypto::{
    AttemptLimiter, PakeClient, PakeServer, PasswordParams, PasswordVerifier, PendingConfirmation,
    PublicIdentity,
};
use kd_proto::v1::{
    Argon2Parameters, AuthChallenge, AuthConfirm, AuthMethod, AuthPake, AuthResult, AuthStatus,
    DesktopUnavailable, PasswordChallenge, PasswordKind, Permission,
};
use zeroize::Zeroizing;

use super::permissions;
use crate::{Error, Result};

/// Authentication inputs proved by the current Noise handshake.
#[derive(Clone, Copy)]
pub struct AuthContext {
    /// Local Ed25519 public key.
    pub local: PublicIdentity,
    /// Remote Ed25519 public key.
    pub peer: PublicIdentity,
    /// Current Noise transcript hash.
    pub handshake_hash: [u8; 32],
}

/// A viewer-supplied password, erased when dropped.
pub struct Password {
    /// Record selected by the viewer.
    pub kind: PasswordKind,
    bytes: Zeroizing<Vec<u8>>,
}

impl Password {
    /// Owns password bytes without making another secret copy.
    pub fn new(kind: PasswordKind, bytes: Vec<u8>) -> Self {
        Self {
            kind,
            bytes: Zeroizing::new(bytes),
        }
    }
}

/// Local authorization policy, shared across connections to preserve attempt quotas.
pub struct AuthPolicy {
    /// Whether stored password factors may be offered for new authentication.
    pub allow_password_auth: bool,
    /// Consumable password record; removed atomically after successful PAKE.
    pub one_time_password: Option<PasswordVerifier>,
    /// Persistent password record.
    pub fixed_password: Option<PasswordVerifier>,
    /// When the current fixed verifier was installed, if known.
    pub fixed_password_set_at: Option<SystemTime>,
    /// Requests a local decision, except for a trusted controller.
    pub require_local_approval: bool,
    /// Combines password and approval; false permits a trusted key to satisfy authentication.
    pub require_all: bool,
    /// Offers local approval alone even when verified passwords also require a host decision.
    pub allow_passwordless_approval: bool,
    /// Keys permitted to bypass local confirmation.
    pub trusted_controllers: Vec<PublicIdentity>,
    /// Maximum permissions this policy may grant.
    pub permissions: Vec<Permission>,
    /// Maximum duration of the local approval callback.
    pub approval_timeout: Duration,
    /// Device-wide attempt quota. Do not create one per connection.
    pub limiter: AttemptLimiter,
}

impl Default for AuthPolicy {
    fn default() -> Self {
        Self {
            allow_password_auth: true,
            one_time_password: None,
            fixed_password: None,
            fixed_password_set_at: None,
            require_local_approval: true,
            require_all: true,
            allow_passwordless_approval: false,
            trusted_controllers: Vec::new(),
            permissions: vec![Permission::View],
            approval_timeout: Duration::from_secs(30),
            limiter: AttemptLimiter::new(),
        }
    }
}

impl AuthPolicy {
    /// Installs a fresh one-time password and releases its consecutive-failure lock.
    /// Rolling attempt quotas remain intact.
    pub fn refresh_one_time_password(&mut self, verifier: PasswordVerifier) {
        self.one_time_password = Some(verifier);
        self.limiter.password_refreshed();
    }

    fn verifier(&self, kind: PasswordKind) -> Option<&PasswordVerifier> {
        match kind {
            PasswordKind::OneTime => self.one_time_password.as_ref(),
            PasswordKind::Fixed => self.fixed_password.as_ref(),
            PasswordKind::Unspecified => None,
        }
    }
}

/// Thread-safe policy shared by all host sessions for one device.
pub type SharedAuthPolicy = Arc<Mutex<AuthPolicy>>;

/// A local decision, with an explicit maximum grant set.
#[derive(Clone, Debug)]
pub enum ApprovalDecision {
    /// Allow only the listed requested permissions.
    Allow(Vec<Permission>),
    /// Refuse the connection.
    Deny,
    /// Refuse the connection because this desktop cannot accept it.
    DesktopUnavailable(DesktopUnavailable),
    /// Refuse the connection because nothing it asks for is allowed on this device.
    NotPermitted,
}

enum HostState {
    Password,
    Confirm(PendingConfirmation),
    Approval,
    Ready,
    Failed,
}

/// Host authentication state machine. Dropping an admitted attempt counts as failure.
pub struct HostAuth {
    context: AuthContext,
    policy: SharedAuthPolicy,
    requested: Vec<Permission>,
    state: HostState,
    needs_approval: bool,
    alternative_approval: bool,
    selected: Option<(PasswordKind, [u8; 16])>,
    fixed_password_set_at: Option<SystemTime>,
    admitted: Option<(Duration, Instant)>,
}

impl HostAuth {
    /// Resolves policy factors and advertises public password parameters only.
    pub fn begin(
        context: AuthContext,
        policy: SharedAuthPolicy,
        requested: &[i32],
    ) -> Result<(Self, AuthChallenge)> {
        let requested = permissions(requested)?;
        let guard = policy.lock().expect("policy lock poisoned");
        let trusted = guard.trusted_controllers.contains(&context.peer);
        let has_password = guard.allow_password_auth
            && (guard.one_time_password.is_some() || guard.fixed_password.is_some());
        let use_password = has_password && (guard.require_all || !trusted);
        let needs_approval =
            guard.require_local_approval && !trusted && (guard.require_all || !use_password);
        let alternative_approval = guard.require_local_approval
            && !trusted
            && (!guard.require_all || guard.allow_passwordless_approval)
            && use_password;
        if !use_password && !needs_approval && !trusted {
            return Err(Error::Authentication(AuthStatus::Denied));
        }
        let mut challenge = AuthChallenge::default();
        if use_password {
            challenge.methods.push(AuthMethod::PasswordPake as i32);
            for kind in [PasswordKind::OneTime, PasswordKind::Fixed] {
                if let Some(verifier) = guard.verifier(kind) {
                    challenge.passwords.push(PasswordChallenge {
                        kind: kind as i32,
                        argon2: Some(parameters(verifier)),
                    });
                }
            }
            if challenge.passwords.len() == 1 {
                challenge.argon2 = challenge.passwords[0].argon2.clone();
            }
        }
        if needs_approval || alternative_approval {
            challenge.methods.push(AuthMethod::LocalApproval as i32);
        }
        if trusted {
            challenge.methods.push(AuthMethod::TrustedKey as i32);
        }
        challenge.require_all = use_password && needs_approval && !alternative_approval;
        drop(guard);
        Ok((
            Self {
                context,
                policy,
                requested,
                state: if use_password {
                    HostState::Password
                } else {
                    HostState::Approval
                },
                needs_approval,
                alternative_approval,
                selected: None,
                fixed_password_set_at: None,
                admitted: None,
            },
            challenge,
        ))
    }

    /// Continues an authorization that the host still holds for the key proven by the handshake.
    pub fn resume(
        context: AuthContext,
        policy: SharedAuthPolicy,
        requested: &[i32],
    ) -> Result<(Self, AuthChallenge)> {
        Ok((
            Self {
                context,
                policy,
                requested: permissions(requested)?,
                state: HostState::Approval,
                needs_approval: true,
                alternative_approval: false,
                selected: None,
                fixed_password_set_at: None,
                admitted: None,
            },
            AuthChallenge {
                methods: vec![AuthMethod::TrustedKey as i32],
                ..Default::default()
            },
        ))
    }

    /// Whether a password message is the next required peer input.
    pub fn needs_password(&self) -> bool {
        matches!(self.state, HostState::Password)
    }

    /// Whether the remaining local approval callback must run.
    pub fn needs_approval(&self) -> bool {
        self.needs_approval
    }

    /// Returns the peer's password kind only after its PAKE proof has been verified.
    pub fn authenticated_password_kind(&self) -> Option<PasswordKind> {
        if !matches!(self.state, HostState::Approval) {
            return None;
        }
        self.selected.map(|(kind, _)| kind)
    }

    /// Timestamp of the fixed verifier that passed PAKE, if available.
    pub(crate) fn fixed_password_set_at(&self) -> Option<SystemTime> {
        self.fixed_password_set_at
    }

    /// Selects local approval as an advertised alternative, without admitting a password guess.
    pub fn choose_local_approval(&mut self) -> Result<()> {
        if !self.alternative_approval || !matches!(self.state, HostState::Password) {
            return Err(Error::Protocol("local approval is not an alternative"));
        }
        self.alternative_approval = false;
        self.needs_approval = true;
        self.state = HostState::Approval;
        Ok(())
    }

    /// Reserves one guess and derives the host PAKE response and transcript confirmation.
    pub fn receive_pake(
        &mut self,
        message: &AuthPake,
        now: Duration,
    ) -> Result<(AuthPake, AuthConfirm)> {
        if !matches!(self.state, HostState::Password) {
            return Err(Error::Protocol("unexpected PAKE message"));
        }
        self.state = HostState::Failed;
        let mut policy = self.policy.lock().expect("policy lock poisoned");
        policy.limiter.check_and_record(self.context.peer, now)?;
        self.admitted = Some((now, Instant::now()));
        let kind = if message.password_kind == 0 {
            match (
                policy.one_time_password.is_some(),
                policy.fixed_password.is_some(),
            ) {
                (true, false) => PasswordKind::OneTime,
                (false, true) => PasswordKind::Fixed,
                _ => return Err(Error::Authentication(AuthStatus::InvalidCredentials)),
            }
        } else {
            PasswordKind::try_from(message.password_kind)
                .map_err(|_| Error::Authentication(AuthStatus::InvalidCredentials))?
        };
        let verifier = policy
            .verifier(kind)
            .ok_or(Error::Authentication(AuthStatus::InvalidCredentials))?;
        self.selected = Some((kind, *verifier.salt()));
        let (pake, response) = PakeServer::start(
            verifier,
            self.context.local,
            self.context.peer,
            &self.context.handshake_hash,
        )?;
        let (pending, confirm) = pake.receive_message(&message.data)?;
        self.state = HostState::Confirm(pending);
        Ok((
            AuthPake {
                data: response,
                password_kind: kind as i32,
            },
            AuthConfirm {
                value: confirm.to_vec(),
            },
        ))
    }

    /// Verifies the viewer and atomically consumes a one-time record. Returns whether it was consumed.
    pub fn receive_confirm(&mut self, message: &AuthConfirm) -> Result<bool> {
        let HostState::Confirm(pending) = std::mem::replace(&mut self.state, HostState::Failed)
        else {
            return Err(Error::Protocol("unexpected PAKE confirmation"));
        };
        pending.finish(&message.value)?;
        let (kind, salt) = self.selected.expect("selected record before confirmation");
        let mut policy = self.policy.lock().expect("policy lock poisoned");
        if policy
            .verifier(kind)
            .is_none_or(|record| record.salt() != &salt)
        {
            return Err(Error::Authentication(AuthStatus::InvalidCredentials));
        }
        let one_time = kind == PasswordKind::OneTime;
        if one_time {
            policy.one_time_password = None;
        } else {
            self.fixed_password_set_at = policy.fixed_password_set_at;
        }
        policy.limiter.record_success(self.context.peer);
        self.admitted = None;
        self.state = HostState::Approval;
        Ok(one_time)
    }

    /// Finalizes authentication after all required factors, intersecting every grant set.
    pub fn complete(&mut self, decision: ApprovalDecision) -> Result<AuthResult> {
        if !matches!(self.state, HostState::Approval) {
            return Err(Error::Protocol("authentication factors incomplete"));
        }
        self.state = HostState::Failed;
        let approved = match decision {
            ApprovalDecision::Allow(approved) => approved,
            ApprovalDecision::Deny => return Err(Error::Authentication(AuthStatus::Denied)),
            ApprovalDecision::DesktopUnavailable(reason) => {
                return Err(Error::DesktopUnavailable(reason));
            }
            ApprovalDecision::NotPermitted => return Err(Error::PermissionDenied),
        };
        let policy = self.policy.lock().expect("policy lock poisoned");
        let grants = self
            .requested
            .iter()
            .copied()
            .filter(|value| {
                policy.permissions.contains(value)
                    && (!self.needs_approval || approved.contains(value))
            })
            .map(|value| value as i32)
            .collect();
        self.state = HostState::Ready;
        Ok(AuthResult {
            status: AuthStatus::Success as i32,
            granted_permissions: grants,
            ..Default::default()
        })
    }
}

impl Drop for HostAuth {
    fn drop(&mut self) {
        if let Some((admitted_at, started)) = self.admitted {
            self.policy
                .lock()
                .expect("policy lock poisoned")
                .limiter
                .record_failure(
                    self.context.peer,
                    admitted_at.saturating_add(started.elapsed()),
                );
        }
    }
}

fn parameters(verifier: &PasswordVerifier) -> Argon2Parameters {
    let params = verifier.params();
    Argon2Parameters {
        salt: verifier.salt().to_vec(),
        memory_kib: params.memory_kib(),
        iterations: params.iterations(),
        parallelism: params.parallelism(),
    }
}

fn parse_parameters(params: &Argon2Parameters) -> Result<([u8; 16], PasswordParams)> {
    let salt = params
        .salt
        .as_slice()
        .try_into()
        .map_err(|_| Error::Protocol("invalid password salt"))?;
    Ok((
        salt,
        PasswordParams::new(params.memory_kib, params.iterations, params.parallelism)?,
    ))
}

enum ViewerState {
    Pake(PakeClient),
    Confirm(PendingConfirmation),
    Verified,
    Failed,
}

/// Viewer PAKE state; success results are rejected until the host proves the password.
pub struct ViewerAuth {
    state: ViewerState,
    requested: Vec<Permission>,
    selected: PasswordKind,
}

impl ViewerAuth {
    /// Selects the advertised local-approval alternative when the viewer supplies no password.
    pub fn local_approval(challenge: &AuthChallenge, requested: &[i32]) -> Result<Self> {
        Self::password_options(challenge)?;
        if challenge.require_all
            || !challenge
                .methods
                .contains(&(AuthMethod::LocalApproval as i32))
        {
            return Err(Error::Protocol("local approval cannot replace password"));
        }
        Ok(Self {
            state: ViewerState::Verified,
            requested: permissions(requested)?,
            selected: PasswordKind::Unspecified,
        })
    }
    /// Validates the challenge and returns the advertised record choices.
    pub fn password_options(challenge: &AuthChallenge) -> Result<Vec<PasswordKind>> {
        if challenge.methods.is_empty() || challenge.methods.len() > 3 {
            return Err(Error::Protocol("invalid authentication methods"));
        }
        for (index, raw) in challenge.methods.iter().enumerate() {
            if !matches!(
                AuthMethod::try_from(*raw),
                Ok(AuthMethod::PasswordPake | AuthMethod::LocalApproval | AuthMethod::TrustedKey)
            ) || challenge.methods[..index].contains(raw)
            {
                return Err(Error::Protocol("unknown authentication method"));
            }
        }
        if !challenge
            .methods
            .contains(&(AuthMethod::PasswordPake as i32))
        {
            return Ok(Vec::new());
        }
        if challenge.passwords.is_empty() {
            parse_parameters(
                challenge
                    .argon2
                    .as_ref()
                    .ok_or(Error::Protocol("missing password parameters"))?,
            )?;
            return Ok(vec![PasswordKind::Unspecified]);
        }
        if challenge.passwords.len() > 2 {
            return Err(Error::Protocol("too many password records"));
        }
        let mut kinds = Vec::new();
        for option in &challenge.passwords {
            let kind = PasswordKind::try_from(option.kind)
                .ok()
                .filter(|kind| *kind != PasswordKind::Unspecified)
                .ok_or(Error::Protocol("unknown password kind"))?;
            if kinds.contains(&kind) {
                return Err(Error::Protocol("duplicate password record"));
            }
            parse_parameters(
                option
                    .argon2
                    .as_ref()
                    .ok_or(Error::Protocol("missing password parameters"))?,
            )?;
            kinds.push(kind);
        }
        Ok(kinds)
    }

    /// Starts the selected password exchange, or waits for approval/trusted-key authorization.
    pub fn begin(
        context: AuthContext,
        challenge: &AuthChallenge,
        password: Option<Password>,
        requested: &[i32],
    ) -> Result<(Self, Option<AuthPake>)> {
        let options = Self::password_options(challenge)?;
        let requested = permissions(requested)?;
        if options.is_empty() {
            return Ok((
                Self {
                    state: ViewerState::Verified,
                    requested,
                    selected: PasswordKind::Unspecified,
                },
                None,
            ));
        }
        let password = password.ok_or(Error::Authentication(AuthStatus::InvalidCredentials))?;
        if !options.contains(&password.kind) {
            return Err(Error::Protocol("password kind was not offered"));
        }
        let params = if challenge.passwords.is_empty() {
            challenge.argon2.as_ref()
        } else {
            challenge
                .passwords
                .iter()
                .find(|option| option.kind == password.kind as i32)
                .and_then(|option| option.argon2.as_ref())
        }
        .ok_or(Error::Protocol("missing password parameters"))?;
        let (salt, params) = parse_parameters(params)?;
        let (pake, data) = PakeClient::start(
            &password.bytes,
            &salt,
            params,
            context.local,
            context.peer,
            &context.handshake_hash,
        )?;
        Ok((
            Self {
                state: ViewerState::Pake(pake),
                requested,
                selected: password.kind,
            },
            Some(AuthPake {
                data,
                password_kind: password.kind as i32,
            }),
        ))
    }

    /// Derives the viewer confirmation after receiving the host's PAKE message.
    pub fn receive_pake(&mut self, message: &AuthPake) -> Result<AuthConfirm> {
        let ViewerState::Pake(pake) = std::mem::replace(&mut self.state, ViewerState::Failed)
        else {
            return Err(Error::Protocol("unexpected PAKE message"));
        };
        if self.selected != PasswordKind::Unspecified
            && message.password_kind != self.selected as i32
        {
            return Err(Error::Protocol("password record changed during exchange"));
        }
        let (pending, confirm) = pake.receive_message(&message.data)?;
        self.state = ViewerState::Confirm(pending);
        Ok(AuthConfirm {
            value: confirm.to_vec(),
        })
    }

    /// Verifies the host's handshake-bound password proof.
    pub fn receive_confirm(&mut self, message: &AuthConfirm) -> Result<()> {
        let ViewerState::Confirm(pending) = std::mem::replace(&mut self.state, ViewerState::Failed)
        else {
            return Err(Error::Protocol("unexpected PAKE confirmation"));
        };
        pending.finish(&message.value)?;
        self.state = ViewerState::Verified;
        Ok(())
    }

    /// Accepts only a verified success with grants drawn from the viewer request.
    pub fn finish(self, result: &AuthResult) -> Result<Vec<Permission>> {
        let status = AuthStatus::try_from(result.status)
            .map_err(|_| Error::Protocol("unknown authentication result"))?;
        if status != AuthStatus::Success {
            return Err(auth_rejection(result, status));
        }
        if !matches!(self.state, ViewerState::Verified) {
            return Err(Error::Protocol("unconfirmed authentication"));
        }
        let grants = permissions(&result.granted_permissions)?;
        if grants.iter().any(|value| !self.requested.contains(value)) {
            return Err(Error::Protocol("unrequested permission granted"));
        }
        Ok(grants)
    }
}

pub(crate) fn auth_rejection(result: &AuthResult, status: AuthStatus) -> Error {
    if !result.granted_permissions.is_empty() {
        return Error::Protocol("failed authentication grants permissions");
    }
    if status == AuthStatus::Denied
        && let Ok(reason) = DesktopUnavailable::try_from(result.desktop_unavailable)
        && reason != DesktopUnavailable::Unspecified
    {
        return Error::DesktopUnavailable(reason);
    }
    if status == AuthStatus::Denied && result.not_permitted {
        return Error::PermissionDenied;
    }
    Error::Authentication(status)
}
