use hkdf::Hkdf;
use sha2::Sha256;
use snow::{
    Builder, HandshakeState,
    params::{CipherChoice, DHChoice, HashChoice},
    resolvers::{CryptoResolver, DefaultResolver},
    types::{Cipher, Dh, Hash, Random},
};
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    DeviceIdentity, Error, PublicIdentity, Result, StreamIdGuard, StreamOpener, StreamPreamble,
    StreamSealer,
};

/// Protocol version appended as a big-endian u32 to the Noise prologue.
pub const PROTOCOL_VERSION: u32 = 1;
/// The Noise protocol's maximum encoded handshake or transport message length.
pub const MAX_HANDSHAKE_MESSAGE_LEN: usize = 65_535;
const SESSION_PATTERN: &str = "Noise_XX_25519_ChaChaPoly_BLAKE2s";
const SERVER_PATTERN: &str = "Noise_IK_25519_ChaChaPoly_BLAKE2s";

/// The device's role in a session; it does not depend on who opened the link.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SessionRole {
    /// The controller sends the first Noise XX message and opens even stream IDs.
    Controller,
    /// The controlled device responds and opens odd stream IDs.
    Device,
}

impl SessionRole {
    pub(crate) fn parity(self) -> u64 {
        match self {
            Self::Controller => 0,
            Self::Device => 1,
        }
    }

    pub(crate) fn peer(self) -> Self {
        match self {
            Self::Controller => Self::Device,
            Self::Device => Self::Controller,
        }
    }

    fn outgoing(self) -> Direction {
        match self {
            Self::Controller => Direction::ControllerToDevice,
            Self::Device => Direction::DeviceToController,
        }
    }
}

/// The direction used to select a session root key.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Direction {
    /// Records sent by the controller to the controlled device.
    ControllerToDevice,
    /// Records sent by the controlled device to the controller.
    DeviceToController,
}

// Use the same getrandom version as SPAKE2, including its target-specific JS
// feature, without global compiler flags or an additional RNG backend.
struct NoiseResolver;

impl Random for NoiseResolver {
    fn try_fill_bytes(&mut self, dest: &mut [u8]) -> std::result::Result<(), snow::Error> {
        getrandom::getrandom(dest).map_err(|_| snow::Error::Rng)
    }
}

impl CryptoResolver for NoiseResolver {
    fn resolve_rng(&self) -> Option<Box<dyn Random>> {
        Some(Box::new(Self))
    }

    fn resolve_dh(&self, choice: &DHChoice) -> Option<Box<dyn Dh>> {
        DefaultResolver.resolve_dh(choice)
    }

    fn resolve_hash(&self, choice: &HashChoice) -> Option<Box<dyn Hash>> {
        DefaultResolver.resolve_hash(choice)
    }

    fn resolve_cipher(&self, choice: &CipherChoice) -> Option<Box<dyn Cipher>> {
        DefaultResolver.resolve_cipher(choice)
    }
}

#[derive(Clone, Copy)]
enum Pattern {
    Session,
    Server,
}

struct Handshake {
    noise: HandshakeState,
    local: PublicIdentity,
    peer: Option<PublicIdentity>,
    expected: Option<PublicIdentity>,
    pattern: Pattern,
    step: usize,
    failed: bool,
}

impl Handshake {
    fn new(
        identity: &DeviceIdentity,
        expected: Option<PublicIdentity>,
        pattern: Pattern,
        initiator: bool,
    ) -> Result<Self> {
        let (name, prefix): (&str, &[u8]) = match pattern {
            Pattern::Session => (SESSION_PATTERN, b"kubedesk/session/1"),
            Pattern::Server => (SERVER_PATTERN, b"kubedesk/server/1"),
        };
        let mut prologue = prefix.to_vec();
        prologue.extend_from_slice(&PROTOCOL_VERSION.to_be_bytes());
        let secret = identity.noise_secret();
        let remote = expected.map(PublicIdentity::to_montgomery);
        let params = name.parse().map_err(|_| Error::HandshakeFailed)?;
        let mut builder = Builder::with_resolver(params, Box::new(NoiseResolver))
            .local_private_key(secret.as_ref())
            .map_err(|_| Error::HandshakeFailed)?
            .prologue(&prologue)
            .map_err(|_| Error::HandshakeFailed)?;
        if matches!(pattern, Pattern::Server) && initiator {
            builder = builder
                .remote_public_key(remote.as_ref().ok_or(Error::InvalidState)?)
                .map_err(|_| Error::HandshakeFailed)?;
        }
        let noise = if initiator {
            builder.build_initiator()
        } else {
            builder.build_responder()
        }
        .map_err(|_| Error::HandshakeFailed)?;
        Ok(Self {
            noise,
            local: identity.public_identity(),
            peer: None,
            expected,
            pattern,
            step: 0,
            failed: false,
        })
    }

    fn carries_identity(&self) -> bool {
        matches!(self.pattern, Pattern::Server) || self.step > 0
    }

    fn write_message(&mut self, payload: &[u8]) -> Result<Vec<u8>> {
        if self.failed || self.noise.is_handshake_finished() || !self.noise.is_my_turn() {
            return Err(Error::InvalidState);
        }
        let overhead = match (self.pattern, self.step) {
            (Pattern::Session, 0) => 32,
            (Pattern::Session, 1) => 128,
            (Pattern::Session, _) => 96,
            (Pattern::Server, 0) => 128,
            (Pattern::Server, _) => 80,
        };
        if payload.len() > MAX_HANDSHAKE_MESSAGE_LEN - overhead {
            return Err(Error::MessageTooLarge);
        }
        let mut body = Zeroizing::new(Vec::with_capacity(payload.len() + 32));
        if self.carries_identity() {
            body.extend_from_slice(self.local.as_bytes());
        }
        body.extend_from_slice(payload);
        // Snow reserves tag space even for the unencrypted first XX payload.
        let padding = if matches!(self.pattern, Pattern::Session) && self.step == 0 {
            16
        } else {
            0
        };
        let mut message = vec![0; payload.len() + overhead + padding];
        match self.noise.write_message(&body, &mut message) {
            Ok(length) => {
                message.truncate(length);
                self.step += 1;
                Ok(message)
            }
            Err(_) => {
                self.failed = true;
                Err(Error::HandshakeFailed)
            }
        }
    }

    fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>> {
        if self.failed || self.noise.is_handshake_finished() || self.noise.is_my_turn() {
            return Err(Error::InvalidState);
        }
        let result = self.read_inner(message);
        if result.is_err() {
            self.failed = true;
        }
        result
    }

    fn read_inner(&mut self, message: &[u8]) -> Result<Vec<u8>> {
        if message.len() > MAX_HANDSHAKE_MESSAGE_LEN {
            return Err(Error::MessageTooLarge);
        }
        let mut body = Zeroizing::new(vec![0; message.len()]);
        let length = self
            .noise
            .read_message(message, &mut body)
            .map_err(|_| Error::HandshakeFailed)?;
        body.truncate(length);
        let offset = if self.carries_identity() {
            let bytes: [u8; 32] = body
                .get(..32)
                .ok_or(Error::IdentityBindingFailed)?
                .try_into()
                .map_err(|_| Error::IdentityBindingFailed)?;
            let presented = PublicIdentity::from_bytes(bytes)?;
            let remote = self
                .noise
                .get_remote_static()
                .ok_or(Error::IdentityBindingFailed)?;
            if !bool::from(presented.to_montgomery().as_slice().ct_eq(remote)) {
                return Err(Error::IdentityBindingFailed);
            }
            if let Some(expected) = self.expected
                && expected != presented
            {
                return Err(Error::PeerKeyMismatch {
                    expected,
                    presented,
                });
            }
            self.peer = Some(presented);
            32
        } else {
            0
        };
        self.step += 1;
        Ok(body[offset..].to_vec())
    }

    fn ready(&self) -> bool {
        !self.failed && self.noise.is_handshake_finished() && self.peer.is_some()
    }
}

/// A three-message Noise XX state machine between controller and device.
///
/// The first message's application payload is public and unauthenticated.
/// Identity prefixes on messages two and three are inserted and removed internally.
pub struct SessionHandshake(Handshake);

impl SessionHandshake {
    /// Starts the controller, optionally pinning the expected device identity.
    pub fn initiator(
        identity: &DeviceIdentity,
        expected_peer: Option<PublicIdentity>,
    ) -> Result<Self> {
        Handshake::new(identity, expected_peer, Pattern::Session, true).map(Self)
    }

    /// Starts the controlled device.
    pub fn responder(identity: &DeviceIdentity) -> Result<Self> {
        Handshake::new(identity, None, Pattern::Session, false).map(Self)
    }

    /// Emits the next handshake message with the supplied application payload.
    pub fn write_message(&mut self, payload: &[u8]) -> Result<Vec<u8>> {
        self.0.write_message(payload)
    }

    /// Authenticates the next inbound message and returns its application payload.
    ///
    /// Any inbound error permanently aborts this handshake.
    pub fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>> {
        self.0.read_message(message)
    }

    /// Reports whether both the Noise exchange and peer identity checks completed.
    pub fn is_finished(&self) -> bool {
        self.0.ready()
    }

    /// Consumes the completed handshake, preserving the transcript and root keys.
    pub fn finish(mut self) -> Result<EstablishedSession> {
        if !self.0.ready() {
            return Err(Error::InvalidState);
        }
        let role = if self.0.noise.is_initiator() {
            SessionRole::Controller
        } else {
            SessionRole::Device
        };
        let h = self
            .0
            .noise
            .get_handshake_hash()
            .try_into()
            .map_err(|_| Error::HandshakeFailed)?;
        let mut roots = self.0.noise.dangerously_get_raw_split();
        let c2d = Zeroizing::new(roots.0);
        let d2c = Zeroizing::new(roots.1);
        roots.zeroize();
        Ok(EstablishedSession {
            peer: self.0.peer.ok_or(Error::InvalidState)?,
            h,
            c2d,
            d2c,
            role,
            send_ids: StreamIdGuard::new(role),
            receive_ids: StreamIdGuard::new(role.peer()),
            datagram_sender_created: false,
            datagram_receiver_created: false,
        })
    }

    /// Consumes a fresh controller handshake for transfer over authenticated local IPC.
    /// The receiving process must take sole ownership before any records are sent.
    #[doc(hidden)]
    pub fn into_controller_handoff(self) -> Result<Zeroizing<[u8; 96]>> {
        let session = self.finish()?;
        if session.role != SessionRole::Controller {
            return Err(Error::InvalidState);
        }
        let mut keys = Zeroizing::new([0; 96]);
        keys[..32].copy_from_slice(&session.h);
        keys[32..64].copy_from_slice(session.c2d.as_ref());
        keys[64..].copy_from_slice(session.d2c.as_ref());
        Ok(keys)
    }
}

/// Completed session keys and the authenticated peer's identity.
///
/// Stream IDs and datagram contexts are reserved here to prevent accidental
/// key/nonce reuse. This object and its record contexts are deliberately not cloneable.
pub struct EstablishedSession {
    peer: PublicIdentity,
    h: [u8; 32],
    c2d: Zeroizing<[u8; 32]>,
    d2c: Zeroizing<[u8; 32]>,
    role: SessionRole,
    send_ids: StreamIdGuard,
    receive_ids: StreamIdGuard,
    datagram_sender_created: bool,
    datagram_receiver_created: bool,
}

impl EstablishedSession {
    /// Takes ownership of the unspent keys from an authenticated local handoff.
    #[doc(hidden)]
    pub fn from_controller_handoff(peer: PublicIdentity, mut keys: Zeroizing<[u8; 96]>) -> Self {
        let role = SessionRole::Controller;
        let mut h = [0; 32];
        h.copy_from_slice(&keys[..32]);
        let mut c2d = Zeroizing::new([0; 32]);
        c2d.copy_from_slice(&keys[32..64]);
        let mut d2c = Zeroizing::new([0; 32]);
        d2c.copy_from_slice(&keys[64..]);
        keys.zeroize();
        Self {
            peer,
            h,
            c2d,
            d2c,
            role,
            send_ids: StreamIdGuard::new(role),
            receive_ids: StreamIdGuard::new(role.peer()),
            datagram_sender_created: false,
            datagram_receiver_created: false,
        }
    }

    /// Returns the peer's Ed25519 identity proved by Noise.
    pub fn peer_identity(&self) -> PublicIdentity {
        self.peer
    }

    /// Returns the final 32-byte Noise handshake hash.
    pub fn handshake_hash(&self) -> &[u8; 32] {
        &self.h
    }

    /// Returns the local session role.
    pub fn role(&self) -> SessionRole {
        self.role
    }

    /// Returns the root-key direction for locally sent records.
    pub fn outgoing_direction(&self) -> Direction {
        self.role.outgoing()
    }

    /// Returns the root-key direction for peer-sent records.
    pub fn incoming_direction(&self) -> Direction {
        self.role.peer().outgoing()
    }

    /// Returns six decimal SAS digits from the high 20 HKDF output bits modulo 10^6.
    ///
    /// Like every short authentication string, collisions remain possible.
    pub fn sas(&self) -> String {
        let mut bytes = [0u8; 3];
        Hkdf::<Sha256>::new(None, &self.h)
            .expand(b"kd-sas", &mut bytes)
            .expect("fixed HKDF output length");
        let bits = u32::from_be_bytes([0, bytes[0], bytes[1], bytes[2]]) >> 4;
        format!("{:06}", bits % 1_000_000)
    }

    /// Reserves a locally opened bidirectional stream and derives both directions.
    ///
    /// Send the preamble once, then use the returned sealer and opener for the two
    /// halves. Controller-opened IDs are even; device-opened IDs are odd.
    pub fn open_stream(
        &mut self,
        preamble: StreamPreamble,
    ) -> Result<(StreamSealer, StreamOpener)> {
        self.send_ids.accept(preamble.logical_id())?;
        Ok(self.stream_pair(preamble))
    }

    /// Accepts a peer-opened bidirectional stream, checking parity and uniqueness.
    pub fn accept_stream(
        &mut self,
        preamble: StreamPreamble,
    ) -> Result<(StreamSealer, StreamOpener)> {
        self.receive_ids.accept(preamble.logical_id())?;
        Ok(self.stream_pair(preamble))
    }

    /// Reserves a peer-opened ID without creating keys, for an unsupported channel.
    /// The caller must reset the transport stream; this ID cannot be used again.
    pub fn reject_stream(&mut self, logical_id: u64) -> Result<()> {
        self.receive_ids.accept(logical_id)
    }

    fn stream_pair(&self, preamble: StreamPreamble) -> (StreamSealer, StreamOpener) {
        let info = self.stream_info(preamble);
        let outgoing = self.derive_key(self.outgoing_direction(), &info);
        let incoming = self.derive_key(self.incoming_direction(), &info);
        (
            StreamSealer::from_key(&outgoing, preamble),
            StreamOpener::from_key(&incoming, preamble),
        )
    }

    fn stream_info(&self, preamble: StreamPreamble) -> Vec<u8> {
        let mut info = b"kd-stream".to_vec();
        info.extend_from_slice(preamble.as_bytes());
        info
    }

    pub(crate) fn stream_key(
        &mut self,
        direction: Direction,
        preamble: StreamPreamble,
        sending: bool,
    ) -> Result<Zeroizing<[u8; 32]>> {
        self.check_direction(direction, sending)?;
        if sending {
            self.send_ids.accept(preamble.logical_id())?;
        } else {
            self.receive_ids.accept(preamble.logical_id())?;
        }
        let info = self.stream_info(preamble);
        Ok(self.derive_key(direction, &info))
    }

    pub(crate) fn datagram_key(
        &mut self,
        direction: Direction,
        sending: bool,
    ) -> Result<Zeroizing<[u8; 32]>> {
        self.check_direction(direction, sending)?;
        let used = if sending {
            &mut self.datagram_sender_created
        } else {
            &mut self.datagram_receiver_created
        };
        if *used {
            return Err(Error::InvalidState);
        }
        *used = true;
        Ok(self.derive_key(direction, b"kd-dgram"))
    }

    fn check_direction(&self, direction: Direction, sending: bool) -> Result<()> {
        let expected = if sending {
            self.outgoing_direction()
        } else {
            self.incoming_direction()
        };
        if direction != expected {
            return Err(Error::InvalidState);
        }
        Ok(())
    }

    fn derive_key(&self, direction: Direction, info: &[u8]) -> Zeroizing<[u8; 32]> {
        let root = match direction {
            Direction::ControllerToDevice => &self.c2d,
            Direction::DeviceToController => &self.d2c,
        };
        let mut key = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(Some(&self.h), root.as_ref())
            .expand(info, key.as_mut())
            .expect("fixed HKDF output length");
        key
    }
}

/// A two-message Noise IK exchange for a client with a pinned server identity.
///
/// Both encrypted payloads carry and validate the sender's Ed25519 identity.
pub struct ServerHandshake(Handshake);

impl ServerHandshake {
    /// Starts a client using a server identity fixed by a trusted channel.
    pub fn initiator(identity: &DeviceIdentity, expected_server: PublicIdentity) -> Result<Self> {
        Handshake::new(identity, Some(expected_server), Pattern::Server, true).map(Self)
    }

    /// Starts a server accepting an authenticated client identity.
    pub fn responder(identity: &DeviceIdentity) -> Result<Self> {
        Handshake::new(identity, None, Pattern::Server, false).map(Self)
    }

    /// Writes the next handshake message.
    pub fn write_message(&mut self, payload: &[u8]) -> Result<Vec<u8>> {
        self.0.write_message(payload)
    }

    /// Authenticates the next message; inbound errors permanently abort the exchange.
    pub fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>> {
        self.0.read_message(message)
    }

    /// Reports whether the exchange and identity validation completed.
    pub fn is_finished(&self) -> bool {
        self.0.ready()
    }

    /// Converts the completed handshake to an ordered Noise transport.
    pub fn finish(self) -> Result<ServerConnection> {
        if !self.0.ready() {
            return Err(Error::InvalidState);
        }
        let h = self
            .0
            .noise
            .get_handshake_hash()
            .try_into()
            .map_err(|_| Error::HandshakeFailed)?;
        Ok(ServerConnection {
            peer: self.0.peer.ok_or(Error::InvalidState)?,
            h,
            transport: self
                .0
                .noise
                .into_transport_mode()
                .map_err(|_| Error::HandshakeFailed)?,
            failed: false,
        })
    }
}

/// The single ordered, encrypted control stream established with a server.
///
/// The caller frames complete Noise messages on its transport.
pub struct ServerConnection {
    peer: PublicIdentity,
    h: [u8; 32],
    transport: snow::TransportState,
    failed: bool,
}

impl ServerConnection {
    /// Returns the authenticated client or server Ed25519 identity.
    pub fn peer_identity(&self) -> PublicIdentity {
        self.peer
    }

    /// Returns the final Noise transcript hash.
    pub fn handshake_hash(&self) -> &[u8; 32] {
        &self.h
    }

    /// Encrypts one message with Noise's implicit outgoing nonce.
    pub fn write_message(&mut self, plaintext: &[u8]) -> Result<Vec<u8>> {
        if self.failed {
            return Err(Error::InvalidState);
        }
        if plaintext.len() > MAX_HANDSHAKE_MESSAGE_LEN - 16 {
            return Err(Error::MessageTooLarge);
        }
        let mut bytes = vec![0; plaintext.len() + 16];
        let length = self
            .transport
            .write_message(plaintext, &mut bytes)
            .map_err(|_| Error::NonceExhausted)?;
        bytes.truncate(length);
        Ok(bytes)
    }

    /// Decrypts one message; any failure permanently closes this control channel.
    pub fn read_message(&mut self, message: &[u8]) -> Result<Vec<u8>> {
        if self.failed {
            return Err(Error::InvalidState);
        }
        if !(16..=MAX_HANDSHAKE_MESSAGE_LEN).contains(&message.len()) {
            self.failed = true;
            return Err(Error::InvalidRecord);
        }
        let mut bytes = Zeroizing::new(vec![0; message.len() - 16]);
        match self.transport.read_message(message, &mut bytes) {
            Ok(length) => Ok(bytes[..length].to_vec()),
            Err(_) => {
                self.failed = true;
                Err(Error::DecryptionFailed)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn raw_write(noise: &mut HandshakeState, body: &[u8]) -> Vec<u8> {
        let mut message = vec![0; body.len() + 128];
        let length = noise.write_message(body, &mut message).unwrap();
        message.truncate(length);
        message
    }

    #[test]
    fn xx_rejects_unbound_missing_and_invalid_identity_payloads_from_either_role() {
        let controller = DeviceIdentity::from_seed([1; 32]);
        let device = DeviceIdentity::from_seed([2; 32]);
        for body in [
            vec![0; 31],
            vec![0; 32],
            controller.public_identity().to_bytes().to_vec(),
        ] {
            let mut a = SessionHandshake::initiator(&controller, None).unwrap();
            let mut b = SessionHandshake::responder(&device).unwrap();
            b.read_message(&a.write_message(&[]).unwrap()).unwrap();
            let message = raw_write(&mut b.0.noise, &body);
            assert!(a.read_message(&message).is_err());
            assert!(matches!(a.finish(), Err(Error::InvalidState)));
        }
        let mut a = SessionHandshake::initiator(&controller, None).unwrap();
        let mut b = SessionHandshake::responder(&device).unwrap();
        b.read_message(&a.write_message(&[]).unwrap()).unwrap();
        a.read_message(&b.write_message(&[]).unwrap()).unwrap();
        let forged = raw_write(&mut a.0.noise, device.public_identity().as_bytes());
        assert!(matches!(
            b.read_message(&forged),
            Err(Error::IdentityBindingFailed)
        ));
        assert!(matches!(b.finish(), Err(Error::InvalidState)));
    }

    #[test]
    fn ik_checks_client_and_server_identity_bindings() {
        let client = DeviceIdentity::from_seed([1; 32]);
        let server = DeviceIdentity::from_seed([2; 32]);
        let mut a = ServerHandshake::initiator(&client, server.public_identity()).unwrap();
        let mut b = ServerHandshake::responder(&server).unwrap();
        let forged = raw_write(&mut a.0.noise, server.public_identity().as_bytes());
        assert!(matches!(
            b.read_message(&forged),
            Err(Error::IdentityBindingFailed)
        ));
        assert!(matches!(b.finish(), Err(Error::InvalidState)));

        let mut a = ServerHandshake::initiator(&client, server.public_identity()).unwrap();
        let mut b = ServerHandshake::responder(&server).unwrap();
        b.read_message(&a.write_message(&[]).unwrap()).unwrap();
        let forged = raw_write(&mut b.0.noise, client.public_identity().as_bytes());
        assert!(matches!(
            a.read_message(&forged),
            Err(Error::IdentityBindingFailed)
        ));
    }

    #[test]
    fn version_and_protocol_domain_are_bound_into_the_transcript() {
        let controller = DeviceIdentity::from_seed([1; 32]);
        let device = DeviceIdentity::from_seed([2; 32]);
        for mut prologue in [
            b"kubedesk/session/1".to_vec(),
            b"kubedesk/server/1".to_vec(),
        ] {
            let version = if prologue == b"kubedesk/session/1" {
                2u32
            } else {
                PROTOCOL_VERSION
            };
            prologue.extend_from_slice(&version.to_be_bytes());
            let mut a = SessionHandshake::initiator(&controller, None).unwrap();
            let secret = device.noise_secret();
            let mut b =
                Builder::with_resolver(SESSION_PATTERN.parse().unwrap(), Box::new(NoiseResolver))
                    .local_private_key(secret.as_ref())
                    .unwrap()
                    .prologue(&prologue)
                    .unwrap()
                    .build_responder()
                    .unwrap();
            let mut payload = vec![0; 1024];
            b.read_message(&a.write_message(&[]).unwrap(), &mut payload)
                .unwrap();
            let reply = raw_write(&mut b, device.public_identity().as_bytes());
            assert!(matches!(
                a.read_message(&reply),
                Err(Error::HandshakeFailed)
            ));
        }
    }

    #[test]
    fn all_xx_message_size_boundaries_are_accepted() {
        let controller = DeviceIdentity::from_seed([1; 32]);
        let device = DeviceIdentity::from_seed([2; 32]);
        let mut a = SessionHandshake::initiator(&controller, None).unwrap();
        let mut b = SessionHandshake::responder(&device).unwrap();
        let first = vec![1; MAX_HANDSHAKE_MESSAGE_LEN - 32];
        assert_eq!(
            b.read_message(&a.write_message(&first).unwrap()).unwrap(),
            first
        );
        let second = vec![2; MAX_HANDSHAKE_MESSAGE_LEN - 128];
        assert!(matches!(
            b.write_message(&vec![0; second.len() + 1]),
            Err(Error::MessageTooLarge)
        ));
        assert_eq!(
            a.read_message(&b.write_message(&second).unwrap()).unwrap(),
            second
        );
        let third = vec![3; MAX_HANDSHAKE_MESSAGE_LEN - 96];
        assert!(matches!(
            a.write_message(&vec![0; third.len() + 1]),
            Err(Error::MessageTooLarge)
        ));
        assert_eq!(
            b.read_message(&a.write_message(&third).unwrap()).unwrap(),
            third
        );
        a.finish().unwrap();
        b.finish().unwrap();
    }

    #[test]
    fn both_ik_message_size_boundaries_are_accepted() {
        let client = DeviceIdentity::from_seed([1; 32]);
        let server = DeviceIdentity::from_seed([2; 32]);
        let mut a = ServerHandshake::initiator(&client, server.public_identity()).unwrap();
        let mut b = ServerHandshake::responder(&server).unwrap();
        let first = vec![1; MAX_HANDSHAKE_MESSAGE_LEN - 128];
        assert!(matches!(
            a.write_message(&vec![0; first.len() + 1]),
            Err(Error::MessageTooLarge)
        ));
        assert_eq!(
            b.read_message(&a.write_message(&first).unwrap()).unwrap(),
            first
        );
        let second = vec![2; MAX_HANDSHAKE_MESSAGE_LEN - 80];
        assert!(matches!(
            b.write_message(&vec![0; second.len() + 1]),
            Err(Error::MessageTooLarge)
        ));
        assert_eq!(
            a.read_message(&b.write_message(&second).unwrap()).unwrap(),
            second
        );
        a.finish().unwrap();
        b.finish().unwrap();
    }
}
