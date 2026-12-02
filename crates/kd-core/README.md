# Connection core

The node owns one device identity, one bidirectional QUIC endpoint, a pinned server
control connection, and the shared host authentication policy. All direct,
control, and QUIC relay connections use that endpoint's UDP socket.

`Node::new(NodeConfig)` opens storage without contacting the server. `host` and
`connect` discover and pin the configured server when needed. An empty server
configuration supports offline `connect_direct` and fixed-port hosting.

`KD_DATA_DIR` overrides platform defaults; an explicit configuration overrides the
environment. Defaults use the application identifier under Application Support
on macOS and XDG_DATA_HOME (falling back to
the user's local data root) on Linux. Windows uses the product name under APPDATA
or ProgramData. The directory contains:

| File | Purpose |
| --- | --- |
| `identity.key` | Ed25519 secret seed |
| `known-peers.json` | Server-scoped or direct-address-scoped peer TOFU |
| `settings.toml` | Device name, last server, registrations, server pins, fixed password verifier |
| `state.lock` | Excludes concurrent processes using the same directory |

Unix directories/files are private (0700/0600). Windows directories use a
protected, inherited ACL for the owner, SYSTEM and Administrators. Passwords are
stored as salted Argon2id records; they are never sent to the rendezvous server.
Use separate data directories for separate installations or concurrent commands.

The build script reads `KD_BRAND_FILE`, or the repository's example configuration.
`build_config()` exposes the embedded display name, application identifier,
default discovery address, server public key and update metadata URL.

Each candidate must complete Noise before entering path selection. The controller
chooses the first direct completion; if relay completes first, it allows direct
another 300 ms. Candidates get a 200 ms direct head start before relay binding.
The host confirms the selected path with the server before acknowledging the
encrypted Ping/Pong selection. A path the server cannot confirm is discarded.
The selection exchange makes both sides agree
on one winner. Losing handshakes and connections are cancelled. Direct QUIC
connections first exchange a `KDN1` prelude and the rendezvous token on a separate
bootstrap stream; offline connections use a zero token. Incoming TLS identities
are matched to the invitation, and Noise verifies the expected device identity.

Run host tasks on a main-thread Tokio LocalSet. Platform objects are constructed,
polled and destroyed there. The SDK supplies an executor with macOS run-loop
pumping; network and encrypted I/O tasks run on runtime workers. Resource factories
can replace capture, cursor, input and encoders. Synthetic resources use a moving
pattern and no-op input. Capture and input dispatch start only after authorization.

Authenticated sessions attach file, clipboard, chat, PTY and tunnel services.
`HostPolicy` supplies a local permission ceiling, optional file root, loopback
tunnel restriction and diagnostic Chat echo switch. Server policy intersects
that ceiling; subsequent restrictions replace grants on active sessions.
Server authorization codes still require local authentication and approval.
Session IDs identify administrative termination and cumulative byte reports.
Graceful shutdown uses encrypted Close/echo; dropping a handle cancels its tasks
and releases platform input.
