use std::{
    collections::{HashMap, VecDeque},
    time::Duration,
};

use argon2::{Algorithm, Argon2, Params, Version};
use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;
use spake2::{Ed25519Group, Identity, Password, Spake2};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::{Error, PublicIdentity, Result};

/// Argon2id v1.3 parameters shared before password authentication.
///
/// The supported budget is at most 19 MiB, two iterations, and one lane.
/// Smaller values support constrained deployments and fast tests.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PasswordParams {
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
}

impl Default for PasswordParams {
    fn default() -> Self {
        Self {
            memory_kib: 19 * 1024,
            iterations: 2,
            parallelism: 1,
        }
    }
}

impl PasswordParams {
    /// Validates parameters, including the client resource budget.
    pub fn new(memory_kib: u32, iterations: u32, parallelism: u32) -> Result<Self> {
        let params = Self {
            memory_kib,
            iterations,
            parallelism,
        };
        params.argon2()?;
        Ok(params)
    }

    /// Returns the memory budget in KiB.
    pub fn memory_kib(self) -> u32 {
        self.memory_kib
    }

    /// Returns the number of memory passes.
    pub fn iterations(self) -> u32 {
        self.iterations
    }

    /// Returns the number of lanes.
    pub fn parallelism(self) -> u32 {
        self.parallelism
    }

    fn argon2(self) -> Result<Params> {
        if self.memory_kib > 19 * 1024 || self.iterations > 2 || self.parallelism != 1 {
            return Err(Error::InvalidPasswordParameters);
        }
        Params::new(self.memory_kib, self.iterations, self.parallelism, Some(32))
            .map_err(|_| Error::InvalidPasswordParameters)
    }
}

/// A salt and Argon2id-derived password equivalent stored by the controlled device.
///
/// The hash permits impersonation if stolen. Persist it as a secret and never
/// transmit it. Only salt and parameters are sent to the controller.
pub struct PasswordVerifier {
    salt: [u8; 16],
    params: PasswordParams,
    hash: Zeroizing<[u8; 32]>,
}

impl PasswordVerifier {
    /// Creates a randomly salted record using the default 19 MiB parameters.
    pub fn new(password: &[u8]) -> Result<Self> {
        Self::with_params(password, PasswordParams::default())
    }

    /// Creates a randomly salted record using validated custom parameters.
    pub fn with_params(password: &[u8], params: PasswordParams) -> Result<Self> {
        let mut salt = [0u8; 16];
        getrandom::getrandom(&mut salt).map_err(|_| Error::RandomUnavailable)?;
        let hash = hash_password(password, &salt, params)?;
        Ok(Self { salt, params, hash })
    }

    /// Restores a persisted password record, validating its parameters.
    pub fn from_parts(salt: [u8; 16], params: PasswordParams, hash: [u8; 32]) -> Result<Self> {
        let hash = Zeroizing::new(hash);
        params.argon2()?;
        Ok(Self { salt, params, hash })
    }

    /// Checks a local secret against this salted verifier in constant time.
    pub fn verify(&self, password: &[u8]) -> Result<bool> {
        use subtle::ConstantTimeEq;
        let candidate = hash_password(password, &self.salt, self.params)?;
        Ok(bool::from(candidate.as_ref().ct_eq(self.hash.as_ref())))
    }

    /// Returns the public salt to advertise to a controller.
    pub fn salt(&self) -> &[u8; 16] {
        &self.salt
    }

    /// Returns the public Argon2id parameters.
    pub fn params(&self) -> PasswordParams {
        self.params
    }

    /// Exports the secret password equivalent in an erase-on-drop buffer.
    pub fn export_hash(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(*self.hash)
    }
}

fn hash_password(
    password: &[u8],
    salt: &[u8; 16],
    params: PasswordParams,
) -> Result<Zeroizing<[u8; 32]>> {
    let params = params.argon2()?;
    // Argon2's allocation convenience API does not erase its memory blocks.
    let mut memory = Zeroizing::new(vec![argon2::Block::default(); params.block_count()]);
    let mut hash = Zeroizing::new([0u8; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into_with_memory(password, salt, hash.as_mut(), memory.as_mut_slice())
        .map_err(|_| Error::AuthenticationFailed)?;
    Ok(hash)
}

struct PakeState {
    spake: Spake2<Ed25519Group>,
    h: [u8; 32],
    client: bool,
}

impl PakeState {
    fn receive_message(self, message: &[u8]) -> Result<(PendingConfirmation, [u8; 32])> {
        let key = Zeroizing::new(
            self.spake
                .finish(message)
                .map_err(|_| Error::AuthenticationFailed)?,
        );
        let outgoing_role = if self.client { b"C" } else { b"D" };
        let incoming_role = if self.client { b"D" } else { b"C" };
        let outgoing = confirmation(&key, outgoing_role, &self.h);
        let expected = Zeroizing::new(confirmation(&key, incoming_role, &self.h));
        Ok((PendingConfirmation { expected }, outgoing))
    }
}

fn confirmation(key: &[u8], role: &[u8], h: &[u8; 32]) -> [u8; 32] {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC accepts any key length");
    mac.update(b"kd-pake-confirm");
    mac.update(role);
    mac.update(h);
    mac.finalize().into_bytes().into()
}

/// Controller-side SPAKE2 state; exchange its message before confirming the key.
pub struct PakeClient(PakeState);

impl PakeClient {
    /// Starts SPAKE2 role A with the stretched password and Ed25519 identities.
    ///
    /// `my_pub`, `peer_pub`, and `h` must come from this completed Noise session.
    /// The returned bytes are the sole outbound PAKE message.
    pub fn start(
        password: &[u8],
        salt: &[u8; 16],
        params: PasswordParams,
        my_pub: PublicIdentity,
        peer_pub: PublicIdentity,
        h: &[u8; 32],
    ) -> Result<(Self, Vec<u8>)> {
        let hash = hash_password(password, salt, params)?;
        let (spake, message) = Spake2::start_a(
            &Password::new(hash.as_ref()),
            &Identity::new(my_pub.as_bytes()),
            &Identity::new(peer_pub.as_bytes()),
        );
        Ok((
            Self(PakeState {
                spake,
                h: *h,
                client: true,
            }),
            message,
        ))
    }

    /// Consumes the peer's PAKE message and emits the local confirmation.
    ///
    /// Authentication is incomplete until the returned state verifies the peer's confirmation.
    pub fn receive_message(self, message: &[u8]) -> Result<(PendingConfirmation, [u8; 32])> {
        self.0.receive_message(message)
    }
}

/// Controlled-device SPAKE2 state using the stored password equivalent.
pub struct PakeServer(PakeState);

impl PakeServer {
    /// Starts SPAKE2 role B; reserve an attempt with `AttemptLimiter` first.
    ///
    /// Pass the local device identity, authenticated controller identity, and
    /// transcript from this Noise session. The returned bytes are the PAKE message.
    pub fn start(
        verifier: &PasswordVerifier,
        my_pub: PublicIdentity,
        peer_pub: PublicIdentity,
        h: &[u8; 32],
    ) -> Result<(Self, Vec<u8>)> {
        let (spake, message) = Spake2::start_b(
            &Password::new(verifier.hash.as_ref()),
            &Identity::new(peer_pub.as_bytes()),
            &Identity::new(my_pub.as_bytes()),
        );
        Ok((
            Self(PakeState {
                spake,
                h: *h,
                client: false,
            }),
            message,
        ))
    }

    /// Consumes the controller's PAKE message and emits the device confirmation.
    pub fn receive_message(self, message: &[u8]) -> Result<(PendingConfirmation, [u8; 32])> {
        self.0.receive_message(message)
    }
}

/// A derived PAKE key awaiting the other role's transcript-bound confirmation.
pub struct PendingConfirmation {
    expected: Zeroizing<[u8; 32]>,
}

impl PendingConfirmation {
    /// Consumes and verifies the peer confirmation in constant time.
    ///
    /// Wrong passwords, changed transcripts, malformed messages, and forged
    /// confirmations all yield `AuthenticationFailed`. A failed state cannot retry.
    pub fn finish(self, confirmation: &[u8]) -> Result<Authenticated> {
        if bool::from(self.expected.as_slice().ct_eq(confirmation)) {
            Ok(Authenticated { _private: () })
        } else {
            Err(Error::AuthenticationFailed)
        }
    }
}

/// Proof that the peer's PAKE key confirmation was accepted for this exchange.
#[derive(Debug)]
pub struct Authenticated {
    _private: (),
}

/// A rolling global attempt quota, per-key failure limits, and password lock.
///
/// The host must keep one limiter per controlled device across connections, reserve
/// each attempt before starting PAKE, and report exactly one outcome per attempt.
/// Incomplete or disconnected attempts count as failures. After successful use,
/// refresh a one-time password and call `password_refreshed`.
#[derive(Default)]
pub struct AttemptLimiter {
    peers: HashMap<PublicIdentity, PeerFailures>,
    global: VecDeque<Duration>,
    last_time: Option<Duration>,
    consecutive_failures: u8,
    locked: bool,
}

#[derive(Default)]
struct PeerFailures {
    times: VecDeque<Duration>,
    locked_until: Option<Duration>,
}

const ATTEMPT_WINDOW: Duration = Duration::from_secs(60);

impl AttemptLimiter {
    /// Allows 120 attempts per minute; five failures in a minute lock a key for a minute.
    pub fn new() -> Self {
        Self::default()
    }

    /// Reserves one attempt at caller-supplied monotonic time.
    ///
    /// Only admitted attempts consume the global quota. Successful attempts do not
    /// consume a per-key quota. Password refresh preserves both rolling limits.
    pub fn check_and_record(&mut self, peer: PublicIdentity, now: Duration) -> Result<()> {
        if self.last_time.is_some_and(|last| now < last) {
            return Err(Error::ClockReversed);
        }
        self.last_time = Some(now);
        self.global.retain(|time| now - *time < ATTEMPT_WINDOW);
        self.peers.retain(|_, failures| {
            failures
                .times
                .retain(|time| now.saturating_sub(*time) < ATTEMPT_WINDOW);
            failures.locked_until = failures.locked_until.filter(|until| now < *until);
            !failures.times.is_empty() || failures.locked_until.is_some()
        });
        if self.locked
            || self.global.len() >= 120
            || self
                .peers
                .get(&peer)
                .is_some_and(|failures| failures.locked_until.is_some())
        {
            return Err(Error::RateLimited);
        }
        self.global.push_back(now);
        Ok(())
    }

    /// Records a failed or abandoned admitted attempt; ten failures lock the password.
    ///
    /// Use the same monotonic clock as admission, sampled when the attempt ends.
    pub fn record_failure(&mut self, peer: PublicIdentity, now: Duration) {
        let failures = self.peers.entry(peer).or_default();
        failures
            .times
            .retain(|time| now.saturating_sub(*time) < ATTEMPT_WINDOW);
        failures.times.push_back(now);
        if failures.times.len() >= 5 {
            failures.locked_until = Some(now.saturating_add(ATTEMPT_WINDOW));
        }
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        if self.consecutive_failures >= 10 {
            self.locked = true;
        }
    }

    /// Clears this key's failures and the password failure streak after success.
    /// An existing password lock still needs a refresh.
    pub fn record_success(&mut self, peer: PublicIdentity) {
        self.peers.remove(&peer);
        self.consecutive_failures = 0;
    }

    /// Clears the password lock after the host actually installs a fresh password.
    pub fn password_refreshed(&mut self) {
        self.consecutive_failures = 0;
        self.locked = false;
    }

    /// Reports whether ten consecutive failures locked the current password.
    pub fn is_locked(&self) -> bool {
        self.locked
    }
}
