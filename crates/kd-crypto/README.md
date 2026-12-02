# Encrypted sessions

`kd-crypto` provides Ed25519 identities, Noise XX device sessions, pinned Noise IK
server connections, SPAKE2 password authentication, and encrypted stream and
datagram records. Protocol processing is synchronous and does no transport I/O.
The caller supplies complete handshake messages, sends returned bytes, and owns
connection policy, timeouts, and link closure.

```rust
use kd_crypto::{
    ChannelType, DeviceIdentity, Result, SessionHandshake, StreamPreamble,
};

fn encrypted_exchange() -> Result<()> {
    let controller = DeviceIdentity::generate()?;
    let device = DeviceIdentity::generate()?;
    let mut a = SessionHandshake::initiator(&controller, Some(device.public_identity()))?;
    let mut b = SessionHandshake::responder(&device)?;
    b.read_message(&a.write_message(&[])?)?;
    a.read_message(&b.write_message(&[])?)?;
    b.read_message(&a.write_message(&[])?)?;
    let (mut a, mut b) = (a.finish()?, b.finish()?);
    assert_eq!(a.sas(), b.sas());

    // Authenticate the peer by password, a trusted key, or user approval before
    // allowing application operations. This example already pins the device key.
    let preamble = StreamPreamble::new(0, ChannelType::Control);
    let (mut a_send, mut a_receive) = a.open_stream(preamble)?;
    let (mut b_send, mut b_receive) = b.accept_stream(preamble)?;
    assert_eq!(b_receive.open(&a_send.seal(b"request")?)?, b"request");
    assert_eq!(a_receive.open(&b_send.seal(b"response")?)?, b"response");
    Ok(())
}
# encrypted_exchange().unwrap();
```

## Password authentication

The controlled device retains a secret `PasswordVerifier`. Send only its salt and
parameters to the controller inside the encrypted control stream. Both sides use
their actual identities and the final Noise handshake hash:

```rust
use kd_crypto::{DeviceIdentity, PakeClient, PakeServer, PasswordVerifier, Result};

fn authenticate(
    controller: &DeviceIdentity,
    device: &DeviceIdentity,
    h: &[u8; 32],
) -> Result<()> {
    let verifier = PasswordVerifier::new(b"shared password")?;
    let (client, c_message) = PakeClient::start(
        b"shared password", verifier.salt(), verifier.params(),
        controller.public_identity(), device.public_identity(), h,
    )?;
    let (server, d_message) = PakeServer::start(
        &verifier, device.public_identity(), controller.public_identity(), h,
    )?;
    let (client, c_confirmation) = client.receive_message(&d_message)?;
    let (server, d_confirmation) = server.receive_message(&c_message)?;
    client.finish(&d_confirmation)?;
    server.finish(&c_confirmation)?;
    Ok(())
}
```

Keep one `AttemptLimiter` across all inbound connections. Reserve each attempt
before starting PAKE, report its success or failure, and count abandonment as a
failure. It permits 120 admitted attempts globally in a rolling minute. Five
failures by one authenticated controller key in a rolling minute lock that key
for one minute after the fifth failure; a success clears that key's failures.
Report the key with each outcome and the monotonic completion time with failures.
Ten consecutive failures lock the current password until the host refreshes it.
Refreshing a password preserves the global quota and per-key failure limits.
One-time passwords must also be replaced after successful use.

## Wire format

- Session handshakes use `Noise_XX_25519_ChaChaPoly_BLAKE2s`; the prologue is
  `kubedesk/session/1` followed by version `1` as a big-endian u32. The first
  application payload is public. Messages two and three prepend the sender's
  32-byte Ed25519 public key to the encrypted payload.
- Server handshakes use `Noise_IK_25519_ChaChaPoly_BLAKE2s`, with prologue
  `kubedesk/server/1` followed by the same version encoding. Both messages prepend
  an Ed25519 identity. Server transport messages use Noise's ordered transport
  mode; the host supplies framing.
- X25519 identity scalars use the first half of SHA-512 of the Ed25519 seed,
  clamped as X25519. Received Ed25519 points must be canonical, nonidentity and
  prime-order, and their Montgomery coordinate must match the Noise static key.
- Fingerprints split the first ten SHA-256 digest bytes into five two-byte
  chunks. Encode each chunk independently with RFC 4648 base32, omit `=` padding,
  and separate the resulting four-character groups with hyphens.
- SAS uses `HKDF-SHA256(ikm=h, salt=none, info="kd-sas")`. Interpret the first
  twenty output bits in big-endian order, reduce modulo 1,000,000, and format six
  decimal digits. SAS collisions are possible; the modulo reduction is biased.
- Password inputs are 32-byte Argon2id v1.3 outputs with a random 16-byte salt.
  Defaults are 19 MiB, two passes, one lane. PAKE role A is the controller and B is
  the device; identity inputs are their Ed25519 keys in that order. Each PAKE
  message is 33 bytes. Confirmation is `HMAC-SHA256(kp, "kd-pake-confirm" || role || h)`,
  where role is the single ASCII byte `C` or `D`. Confirmations are 32 bytes.
- Stream preambles are `[u64 logical_id][u32 channel]` in big-endian order.
  Controllers open even IDs, devices odd IDs. IDs must be unique within a session;
  streams may arrive in any order.
  Derive each directional key with `HKDF-SHA256(ikm=root, salt=h,
  info="kd-stream" || preamble)`. Records are `[u32 ciphertext_length][ciphertext]`
  with a big-endian length including the 16-byte tag. ChaCha20-Poly1305 authenticates
  the preamble as associated data and uses four zero nonce bytes followed by the
  implicit u64 counter in little-endian order. Counters start at zero. Maximum
  record plaintext is 65,536 bytes.
- Datagram keys use the same HKDF inputs with `info="kd-dgram"`. Records are
  `[u64 counter][ciphertext]` with a big-endian explicit counter, the same nonce
  layout, and empty associated data. A 2048-bit window accepts fresh reordered
  packets and changes only after successful authentication. The library permits
  up to 65,536 plaintext bytes; the host must honor its transport's smaller MTU.
- The counter value `u64::MAX` is reserved. Establish a fresh session on exhaustion.

Use `open_stream` and `accept_stream` for both halves of a bidirectional stream.
`StreamSealer::new` and `StreamOpener::new` reserve an ID for a unidirectional
stream instead. Contexts cannot be recreated with the same session and ID;
dropping a datagram context also does not permit a replacement that resets its
nonce. ID tracking retains a contiguous used-prefix watermark and at most 4096
out-of-order IDs per guard. Filling gaps releases entries; a full set rejects
additional sparse opens with `StreamIdLimit` without forgetting used IDs.
Sequential opens are limited only by the ID space. Unknown channel types are rejected
for the host to reset.

## Persistence and failure handling

The default `std-fs` feature exposes explicit seed and JSON peer-cache operations.
Seed creation refuses overwrite; Unix files use and require mode 0600. On Windows
the installer must protect the identity directory's ACL. `JsonKnownPeers` replaces
its file atomically; coordinate concurrent access in the host. `check_tofu` stores
new keys and preserves changed keys until the user explicitly approves replacement.
First-use trust still requires an authenticated source or SAS comparison.

Any handshake input error aborts that handshake. Stream decryption failures abort
the opener; the host must close the session link. `take_record` supports fragmented
input; drain it and call `finish_records` at EOF to reject partial records. Detecting
an entirely removed suffix at a record boundary requires an application-level
authenticated close message. Invalid datagrams can be dropped while receiving
continues. Every PAKE message or confirmation failure returns `AuthenticationFailed`.

Owned seeds, root keys, derived keys, stretched passwords, PAKE output keys,
pending confirmations, and Argon2 work memory are erased on drop. Secret-owning
types have no `Debug` or `Clone` implementation. The upstream Noise and SPAKE2
implementations retain internal copies that their public APIs cannot erase; this
library cannot guarantee complete process-memory erasure. The stored password
hash is a password equivalent and must be protected as a secret.

## Browser builds

```sh
cargo build -p kd-crypto --target wasm32-unknown-unknown --no-default-features
```

The browser target enables `getrandom`'s `js` feature through a target-specific
dependency. No global RNG compiler flags are needed. This produces a Rust library
for integration with a browser host; the host supplies any JavaScript bindings.
