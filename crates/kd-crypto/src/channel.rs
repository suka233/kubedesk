use std::collections::BTreeSet;

use chacha20poly1305::{
    ChaCha20Poly1305, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use zeroize::Zeroizing;

use crate::{Direction, Error, EstablishedSession, Result, SessionRole};

/// Maximum plaintext size for a stream record or encrypted datagram.
pub const MAX_PLAINTEXT_LEN: usize = 64 * 1024;
const TAG_LEN: usize = 16;
const MAX_CIPHERTEXT_LEN: usize = MAX_PLAINTEXT_LEN + TAG_LEN;
const REPLAY_WINDOW_BITS: usize = 2048;
const MAX_PENDING_STREAM_IDS: usize = 4096;

/// Supported logical stream channel types; unknown values should reset the stream.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum ChannelType {
    /// Session control messages and authentication.
    Control = 0,
    /// Encoded display video.
    Video = 1,
    /// Keyboard and pointer input.
    Input = 2,
    /// Cursor metadata.
    Cursor = 3,
    /// Clipboard contents.
    Clipboard = 4,
    /// File transfer.
    File = 5,
    /// Terminal sessions.
    Terminal = 6,
    /// Network tunnel data.
    Tunnel = 7,
    /// Encoded audio.
    Audio = 8,
    /// Chat messages.
    Chat = 9,
    /// Agent messages.
    Agent = 10,
    /// Host-authorized system actions and device metadata.
    System = 11,
    /// Window workspace operations and screenshots.
    Workspace = 12,
    /// Two-way voice call signaling and microphone media.
    Voice = 13,
    /// Authorized camera control and video.
    Camera = 14,
    /// Live desktop annotations.
    Annotation = 15,
    /// Participant presence, collaboration pointers and control arbitration.
    Presence = 16,
}

impl TryFrom<u32> for ChannelType {
    type Error = Error;

    fn try_from(value: u32) -> Result<Self> {
        match value {
            0 => Ok(Self::Control),
            1 => Ok(Self::Video),
            2 => Ok(Self::Input),
            3 => Ok(Self::Cursor),
            4 => Ok(Self::Clipboard),
            5 => Ok(Self::File),
            6 => Ok(Self::Terminal),
            7 => Ok(Self::Tunnel),
            8 => Ok(Self::Audio),
            9 => Ok(Self::Chat),
            10 => Ok(Self::Agent),
            11 => Ok(Self::System),
            12 => Ok(Self::Workspace),
            13 => Ok(Self::Voice),
            14 => Ok(Self::Camera),
            15 => Ok(Self::Annotation),
            16 => Ok(Self::Presence),
            unknown => Err(Error::UnsupportedChannel(unknown)),
        }
    }
}

/// A 12-byte cleartext stream preamble: big-endian u64 ID, then u32 channel type.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct StreamPreamble([u8; 12]);

impl StreamPreamble {
    /// Encodes a logical stream ID and a supported channel type.
    pub fn new(logical_id: u64, channel: ChannelType) -> Self {
        let mut bytes = [0u8; 12];
        bytes[..8].copy_from_slice(&logical_id.to_be_bytes());
        bytes[8..].copy_from_slice(&(channel as u32).to_be_bytes());
        Self(bytes)
    }

    /// Parses a network preamble and rejects unknown channel types.
    pub fn from_bytes(bytes: [u8; 12]) -> Result<Self> {
        let preamble = Self(bytes);
        preamble.channel()?;
        Ok(preamble)
    }

    /// Returns the preamble's logical stream ID.
    pub fn logical_id(self) -> u64 {
        u64::from_be_bytes(self.0[..8].try_into().expect("fixed preamble ID length"))
    }

    /// Returns the preamble's supported channel type.
    pub fn channel(self) -> Result<ChannelType> {
        u32::from_be_bytes(self.0[8..].try_into().expect("fixed preamble type length")).try_into()
    }

    /// Borrows the exact bytes authenticated by every record.
    pub fn as_bytes(&self) -> &[u8; 12] {
        &self.0
    }

    /// Returns the encoded preamble to send at the beginning of the stream.
    pub fn to_bytes(self) -> [u8; 12] {
        self.0
    }
}

/// Rejects wrong-parity and reused IDs without requiring stream arrival order.
///
/// A low watermark covers the contiguous used prefix. At most 4096 IDs beyond
/// that prefix are retained; further sparse opens fail with `StreamIdLimit`.
/// Filling a gap releases entries; sequential opens are limited only by the ID space.
pub struct StreamIdGuard {
    opener: SessionRole,
    next: u64,
    pending: BTreeSet<u64>,
}

impl StreamIdGuard {
    /// Creates a guard for the role that opens the streams being checked.
    pub fn new(opener: SessionRole) -> Self {
        Self {
            opener,
            next: 0,
            pending: BTreeSet::new(),
        }
    }

    /// Accepts a fresh stream ID; rejected IDs do not change the guard.
    pub fn accept(&mut self, logical_id: u64) -> Result<()> {
        let index = logical_id / 2;
        if logical_id % 2 != self.opener.parity()
            || index < self.next
            || self.pending.contains(&index)
        {
            return Err(Error::InvalidStreamId);
        }
        if index == self.next {
            // The largest index is 2^63 - 1, so the watermark cannot wrap.
            self.next += 1;
            while self.pending.remove(&self.next) {
                self.next += 1;
            }
        } else {
            if self.pending.len() == MAX_PENDING_STREAM_IDS {
                return Err(Error::StreamIdLimit);
            }
            self.pending.insert(index);
        }
        Ok(())
    }
}

fn cipher(key: &Zeroizing<[u8; 32]>) -> ChaCha20Poly1305 {
    ChaCha20Poly1305::new_from_slice(key.as_ref()).expect("fixed 32-byte key")
}

// Match Noise's ChaChaPoly convention: four zero bytes and a little-endian u64.
fn nonce(counter: u64) -> Nonce {
    let mut bytes = [0u8; 12];
    bytes[4..].copy_from_slice(&counter.to_le_bytes());
    bytes.into()
}

/// Seals ordered records for one logical stream using an implicit nonce counter.
pub struct StreamSealer {
    cipher: ChaCha20Poly1305,
    preamble: StreamPreamble,
    counter: u64,
}

impl StreamSealer {
    /// Reserves a new local unidirectional stream and derives its directional key.
    ///
    /// IDs must be unique and have the local role's parity.
    /// Use `EstablishedSession::open_stream` for a bidirectional stream.
    pub fn new(
        session: &mut EstablishedSession,
        direction: Direction,
        preamble: StreamPreamble,
    ) -> Result<Self> {
        let key = session.stream_key(direction, preamble, true)?;
        Ok(Self::from_key(&key, preamble))
    }

    pub(crate) fn from_key(key: &Zeroizing<[u8; 32]>, preamble: StreamPreamble) -> Self {
        Self {
            cipher: cipher(key),
            preamble,
            counter: 0,
        }
    }

    /// Encrypts at most 64 KiB, prefixing the ciphertext with a big-endian u32 length.
    pub fn seal(&mut self, plaintext: &[u8]) -> Result<Vec<u8>> {
        if plaintext.len() > MAX_PLAINTEXT_LEN {
            return Err(Error::MessageTooLarge);
        }
        if self.counter == u64::MAX {
            return Err(Error::NonceExhausted);
        }
        let encrypted = self
            .cipher
            .encrypt(
                &nonce(self.counter),
                Payload {
                    msg: plaintext,
                    aad: self.preamble.as_bytes(),
                },
            )
            .map_err(|_| Error::MessageTooLarge)?;
        self.counter += 1;
        let mut record = Vec::with_capacity(4 + encrypted.len());
        record.extend_from_slice(&(encrypted.len() as u32).to_be_bytes());
        record.extend_from_slice(&encrypted);
        Ok(record)
    }
}

/// Opens one ordered stream, permanently rejecting further records after any failure.
///
/// The host must close the session's link on a stream authentication failure.
pub struct StreamOpener {
    cipher: ChaCha20Poly1305,
    preamble: StreamPreamble,
    counter: u64,
    failed: bool,
}

impl StreamOpener {
    /// Reserves a peer-opened unidirectional stream and derives its directional key.
    ///
    /// Parity and uniqueness are checked against the session's peer IDs.
    /// Use `EstablishedSession::accept_stream` for a bidirectional stream.
    pub fn new(
        session: &mut EstablishedSession,
        direction: Direction,
        preamble: StreamPreamble,
    ) -> Result<Self> {
        let key = session.stream_key(direction, preamble, false)?;
        Ok(Self::from_key(&key, preamble))
    }

    pub(crate) fn from_key(key: &Zeroizing<[u8; 32]>, preamble: StreamPreamble) -> Self {
        Self {
            cipher: cipher(key),
            preamble,
            counter: 0,
            failed: false,
        }
    }

    /// Authenticates exactly one complete length-prefixed record.
    ///
    /// Replay, reordering, modification, and partial records abort this opener.
    pub fn open(&mut self, record: &[u8]) -> Result<Vec<u8>> {
        if self.failed {
            return Err(Error::InvalidState);
        }
        let result = self.open_inner(record);
        if result.is_err() {
            self.failed = true;
        }
        result
    }

    fn open_inner(&mut self, record: &[u8]) -> Result<Vec<u8>> {
        let length = record_length(record)?.ok_or(Error::InvalidRecord)?;
        if length + 4 != record.len() {
            return Err(Error::InvalidRecord);
        }
        if self.counter == u64::MAX {
            return Err(Error::NonceExhausted);
        }
        let plaintext = self
            .cipher
            .decrypt(
                &nonce(self.counter),
                Payload {
                    msg: &record[4..],
                    aad: self.preamble.as_bytes(),
                },
            )
            .map_err(|_| Error::DecryptionFailed)?;
        self.counter += 1;
        Ok(plaintext)
    }
}

fn record_length(bytes: &[u8]) -> Result<Option<usize>> {
    let Some(header) = bytes.get(..4) else {
        return Ok(None);
    };
    let length =
        u32::from_be_bytes(header.try_into().expect("fixed record header length")) as usize;
    if !(TAG_LEN..=MAX_CIPHERTEXT_LEN).contains(&length) {
        return Err(Error::InvalidRecord);
    }
    Ok(Some(length))
}

/// Removes one complete record, preserving any partial next record in the buffer.
///
/// Invalid lengths fail as soon as the four-byte header arrives. The host should
/// bound transport buffering and call `finish_records` at EOF.
pub fn take_record(buffer: &mut Vec<u8>) -> Result<Option<Vec<u8>>> {
    let Some(length) = record_length(buffer)? else {
        return Ok(None);
    };
    if buffer.len() < length + 4 {
        return Ok(None);
    }
    Ok(Some(buffer.drain(..length + 4).collect()))
}

/// Checks for truncated framing at EOF after all complete records have been drained.
///
/// Record-boundary truncation needs an application-level authenticated close
/// message; the record format alone cannot detect an entirely missing suffix.
pub fn finish_records(buffer: &[u8]) -> Result<()> {
    if buffer.is_empty() {
        Ok(())
    } else {
        Err(Error::InvalidRecord)
    }
}

/// Encrypts datagrams using one directional counter for the entire session.
pub struct DatagramSealer {
    cipher: ChaCha20Poly1305,
    counter: u64,
}

impl DatagramSealer {
    /// Reserves the session's only outgoing datagram context.
    pub fn new(session: &mut EstablishedSession, direction: Direction) -> Result<Self> {
        let key = session.datagram_key(direction, true)?;
        Ok(Self {
            cipher: cipher(&key),
            counter: 0,
        })
    }

    /// Emits a big-endian u64 counter followed by authenticated ciphertext.
    ///
    /// The host must additionally honor its transport's datagram MTU.
    pub fn seal(&mut self, plaintext: &[u8]) -> Result<Vec<u8>> {
        if plaintext.len() > MAX_PLAINTEXT_LEN {
            return Err(Error::MessageTooLarge);
        }
        if self.counter == u64::MAX {
            return Err(Error::NonceExhausted);
        }
        let encrypted = self
            .cipher
            .encrypt(&nonce(self.counter), plaintext)
            .map_err(|_| Error::MessageTooLarge)?;
        let mut record = Vec::with_capacity(8 + encrypted.len());
        record.extend_from_slice(&self.counter.to_be_bytes());
        record.extend_from_slice(&encrypted);
        self.counter += 1;
        Ok(record)
    }
}

/// Authenticates datagrams, rejecting duplicates with a 2048-bit sliding window.
///
/// Invalid packets do not advance the window or terminate the receiver.
pub struct DatagramOpener {
    cipher: ChaCha20Poly1305,
    window: ReplayWindow,
}

impl DatagramOpener {
    /// Reserves the session's only incoming datagram context.
    pub fn new(session: &mut EstablishedSession, direction: Direction) -> Result<Self> {
        let key = session.datagram_key(direction, false)?;
        Ok(Self {
            cipher: cipher(&key),
            window: ReplayWindow::default(),
        })
    }

    /// Authenticates and opens a fresh datagram, allowing in-window reordering.
    pub fn open(&mut self, record: &[u8]) -> Result<Vec<u8>> {
        if !(8 + TAG_LEN..=8 + MAX_CIPHERTEXT_LEN).contains(&record.len()) {
            return Err(Error::InvalidRecord);
        }
        let counter = u64::from_be_bytes(record[..8].try_into().expect("checked counter length"));
        if counter == u64::MAX {
            return Err(Error::NonceExhausted);
        }
        self.window.check(counter)?;
        let plaintext = self
            .cipher
            .decrypt(&nonce(counter), &record[8..])
            .map_err(|_| Error::DecryptionFailed)?;
        self.window.insert(counter);
        Ok(plaintext)
    }
}

#[derive(Default)]
struct ReplayWindow {
    highest: Option<u64>,
    bits: [u64; REPLAY_WINDOW_BITS / 64],
}

impl ReplayWindow {
    fn check(&self, counter: u64) -> Result<()> {
        if let Some(highest) = self.highest
            && counter <= highest
        {
            let age = highest - counter;
            if age >= REPLAY_WINDOW_BITS as u64
                || self.bits[age as usize / 64] & (1u64 << (age % 64)) != 0
            {
                return Err(Error::ReplayDetected);
            }
        }
        Ok(())
    }

    fn insert(&mut self, counter: u64) {
        match self.highest {
            None => self.highest = Some(counter),
            Some(highest) if counter > highest => {
                let distance = counter - highest;
                if distance >= REPLAY_WINDOW_BITS as u64 {
                    self.bits.fill(0);
                } else {
                    let words = distance as usize / 64;
                    let shift = distance as usize % 64;
                    for index in (0..self.bits.len()).rev() {
                        self.bits[index] = if index < words {
                            0
                        } else {
                            let mut value = self.bits[index - words] << shift;
                            if shift > 0 && index > words {
                                value |= self.bits[index - words - 1] >> (64 - shift);
                            }
                            value
                        };
                    }
                }
                self.highest = Some(counter);
            }
            _ => {}
        }
        let age = (self.highest.expect("insert initializes window") - counter) as usize;
        self.bits[age / 64] |= 1u64 << (age % 64);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stream_ids_remain_unique_across_reordering_and_prefix_compaction() {
        for role in [SessionRole::Controller, SessionRole::Device] {
            let mut guard = StreamIdGuard::new(role);
            for block in 0..20_u64 {
                for offset in 0..1024 {
                    let index = block * 1024 + (offset * 509 + 777) % 1024;
                    let id = index * 2 + role.parity();
                    guard.accept(id).unwrap();
                    assert!(matches!(guard.accept(id), Err(Error::InvalidStreamId)));
                    assert!(matches!(guard.accept(id ^ 1), Err(Error::InvalidStreamId)));
                }
                assert_eq!(guard.next, (block + 1) * 1024);
                assert!(guard.pending.is_empty());
                assert!(matches!(
                    guard.accept(role.parity()),
                    Err(Error::InvalidStreamId)
                ));
            }
        }
    }

    #[test]
    fn stream_id_memory_is_bounded_without_forgetting_or_skipping_ids() {
        for role in [SessionRole::Controller, SessionRole::Device] {
            let mut guard = StreamIdGuard::new(role);
            for index in 1..=MAX_PENDING_STREAM_IDS as u64 {
                guard.accept(index * 2 + role.parity()).unwrap();
            }
            assert_eq!(guard.pending.len(), MAX_PENDING_STREAM_IDS);
            let next = (MAX_PENDING_STREAM_IDS as u64 + 1) * 2 + role.parity();
            assert!(matches!(guard.accept(next), Err(Error::StreamIdLimit)));
            assert!(matches!(
                guard.accept(2 + role.parity()),
                Err(Error::InvalidStreamId)
            ));
            assert_eq!(guard.pending.len(), MAX_PENDING_STREAM_IDS);
            assert_eq!(guard.next, 0);
            // Even a full set accepts the missing prefix, recovering all its space.
            guard.accept(role.parity()).unwrap();
            assert!(guard.pending.is_empty());
            guard.accept(next).unwrap();
            assert!(matches!(
                guard.accept(2 + role.parity()),
                Err(Error::InvalidStreamId)
            ));
            // A huge jump neither advances the watermark nor expires an unseen ID.
            let last = u64::MAX - (1 - role.parity());
            guard.accept(last).unwrap();
            guard.accept(next + 2).unwrap();
            assert!(matches!(guard.accept(last), Err(Error::InvalidStreamId)));
        }
    }

    #[test]
    fn stream_id_watermark_does_not_wrap_at_the_end_of_either_id_space() {
        for role in [SessionRole::Controller, SessionRole::Device] {
            let mut guard = StreamIdGuard::new(role);
            guard.next = (1 << 63) - 2;
            let last = u64::MAX - (1 - role.parity());
            guard.accept(last).unwrap();
            guard.accept(last - 2).unwrap();
            assert_eq!(guard.next, 1 << 63);
            assert!(guard.pending.is_empty());
            for id in [role.parity(), last - 2, last] {
                assert!(matches!(guard.accept(id), Err(Error::InvalidStreamId)));
            }
        }
    }

    #[test]
    fn stream_and_datagram_counters_never_wrap() {
        let key = Zeroizing::new([7; 32]);
        let preamble = StreamPreamble::new(0, ChannelType::Control);
        let mut sealer = StreamSealer::from_key(&key, preamble);
        let mut opener = StreamOpener::from_key(&key, preamble);
        sealer.counter = u64::MAX - 1;
        opener.counter = u64::MAX - 1;
        let record = sealer.seal(b"last").unwrap();
        assert_eq!(opener.open(&record).unwrap(), b"last");
        assert!(matches!(
            sealer.seal(b"overflow"),
            Err(Error::NonceExhausted)
        ));
        assert!(matches!(opener.open(&record), Err(Error::NonceExhausted)));

        let mut sealer = DatagramSealer {
            cipher: cipher(&key),
            counter: u64::MAX - 1,
        };
        let mut opener = DatagramOpener {
            cipher: cipher(&key),
            window: ReplayWindow::default(),
        };
        let record = sealer.seal(b"last").unwrap();
        assert_eq!(opener.open(&record).unwrap(), b"last");
        assert!(matches!(
            sealer.seal(b"overflow"),
            Err(Error::NonceExhausted)
        ));
        let mut exhausted = record;
        exhausted[..8].copy_from_slice(&u64::MAX.to_be_bytes());
        assert!(matches!(
            opener.open(&exhausted),
            Err(Error::NonceExhausted)
        ));
    }

    #[test]
    fn window_matches_a_set_through_word_boundaries_and_large_gaps() {
        use std::collections::BTreeSet;
        let mut window = ReplayWindow::default();
        let mut seen = BTreeSet::new();
        let mut highest = 0u64;
        let mut state = 7u64;
        for _ in 0..20_000 {
            // Deterministic test scheduling, never a source of cryptographic randomness.
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let counter = match state % 5 {
                0 => highest + 1,
                1 => highest + 64,
                2 => highest + 2048,
                _ => highest.saturating_sub((state >> 16) % 2100),
            };
            let expected =
                !seen.contains(&counter) && (counter > highest || highest - counter < 2048);
            assert_eq!(window.check(counter).is_ok(), expected);
            if expected {
                window.insert(counter);
                highest = highest.max(counter);
                seen.insert(counter);
            }
        }
    }
}
