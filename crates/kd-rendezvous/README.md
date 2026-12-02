# kd-rendezvous

Discovery, server key pinning, encrypted control connections, and relay binding.

```rust,no_run
use std::sync::Arc;
use kd_crypto::DeviceIdentity;
use kd_proto::v1::{PeerRole, Platform};
use kd_rendezvous::{ControlConnection, Event, ServerPin, Transports, discover_with_pin};

# async fn example() -> Result<(), Box<dyn std::error::Error>> {
let identity = Arc::new(DeviceIdentity::generate()?);
let mut pin = ServerPin::Tofu(None);
let (info, status) = discover_with_pin("http://example.com:8080", &mut pin).await?;
if status.first_use {
    // Show the risk and fingerprint, then persist the pin in the application's store.
    println!("Verify server fingerprint: {}", status.fingerprint);
}
let transports = Transports::new(&identity)?;
let control = ControlConnection::connect(info, identity, transports).await?;
let mut events = control.events();
let id = control.register(None, "Example device", Platform::Linux, vec![]).await?;
while let Event::IncomingConnection(incoming) = events.recv().await? {
    let link = control.relay_bind(&incoming.token, PeerRole::Device).await?;
    // The session layer performs its peer-to-peer handshake and authorization here.
    link.close("example complete");
}
# let _ = id;
# Ok(())
# }
```

`discover` accepts an HTTP(S) origin or a bare `host[:port]`. Bare addresses probe
HTTPS, then HTTP; explicit HTTPS never falls back. HTTPS uses rustls with ring
and system trust. Redirects are disabled and discovery bodies are limited to
64 KiB. Call `ServerPin::verify` or `discover_with_pin` before connecting.
`BuiltIn` and `Manual` pins must come from a trusted channel. `Tofu(None)` returns
`first_use = true` for the caller's risk prompt; the caller owns persistence.
A mismatch leaves the previous pin intact and returns `ServerKeyMismatch`.

`Transports` keeps a reusable QUIC endpoint. The default QUIC timeout is three
seconds; failed QUIC connections, including their Noise handshake, fall back to
WS when enabled. `websocket_only()` disables UDP. Keep the endpoint's identity
equal to the control identity. `Transports::new` binds a dual-stack IPv6 socket;
applications needing another bind policy can supply their own `QuicEndpoint`.
`local_candidates` collects non-loopback, non-link-local IPv4/IPv6 interface
addresses and the endpoint's UDP port. Successful QUIC registration supplies
the observed address, which is included in later connection requests.

`register` returns the assigned, lowercase ID. `connect_request` automatically
registers an unregistered controller. Calls are serialized because the protocol
supports one outstanding request per control connection. Subscribe to `events`
before registering; a lagging broadcast subscriber must handle `Lagged` errors.
Heartbeats run every five seconds. Disconnects fail in-flight requests and retry
after 1, 2, 4, 8, 16, then 30 seconds, restoring the last successful registration.
Successful restoration emits `Reconnected`. Requests are not automatically
replayed, and dropping the handle stops reconnection.

Both control and relay links run Noise IK on their first bidirectional stream.
Frames are `[u32 big-endian length][Noise message]`, with at most 65,535 bytes of
ciphertext and 65,519 bytes of transport plaintext. Each transport plaintext is
one protobuf `RendezvousMessage`. A first `RelayBind` selects a relay connection;
other control messages select the control loop. Relay binding verifies the
participant's authenticated identity against its token role. The bootstrap
stream ends after both `RelayBound` messages; subsequent streams and datagrams
are transparent. Bind both roles concurrently.

Use `control.relay_bind(token, role)` or the free
`relay_bind(info, token, role, identity, transports)` function. The additional
identity arguments let a caller authenticate independently of a control handle.
The returned `Link` still needs the session layer's end-to-end encryption and
authorization before carrying application data.
