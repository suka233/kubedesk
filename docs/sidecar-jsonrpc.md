# Headless service and C SDK

`kubedesk-sidecar` provides JSON-RPC 2.0 over UTF-8 NDJSON: one JSON object per
line. Standard output contains protocol messages only; diagnostics go to standard
error. Requests, responses and notifications share the same connection. Match
responses by `id`, and continuously read notifications while requests are pending.
Approval must remain responsive while a `connect` request is pending.

```sh
cargo build -p kd-sidecar
target/debug/kubedesk-sidecar
```

The service opens no application windows. The host application draws approval
dialogs and the active-control indicator using `approval.request`,
`session.started` and `session.ended`. Track incoming session IDs individually;
remove the indicator only after the last incoming session ends.

## Initialization and lifetime

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"server":"http://127.0.0.1:8080","data_dir":"data/embedded-device","device_name":"Example device","brand":{"product_name":"Example Support"},"log":true}}
{"jsonrpc":"2.0","method":"server.status","params":{"status":"online"}}
{"jsonrpc":"2.0","id":1,"result":{"device_id":"123456789","fingerprint":"AAAA-AAAA-AAAA-AAAA-AAAA","server_fingerprint":"BBBB-BBBB-BBBB-BBBB-BBBB","server_first_use":true}}
```

The fingerprints and IDs above are illustrative. Initialization creates or loads
an identity, verifies the server pin, and registers the device. It succeeds once
per connection. `server` is required; an empty string selects offline hosting.
Offline initialization returns a stable identity-derived ID, a null
`server_fingerprint`, and `server_first_use:false`; ID-based `connect` then returns
`offline`. Initialization does not start hosting.

Verify a first-use server fingerprint through a trusted channel before enabling
access. Later discovery with a changed key fails with `server_key_mismatch`.
An independently verified server pin may also be embedded using `KD_BRAND_FILE`.
The SDK's build-time branding settings apply to both interfaces.

`data_dir` uses the SDK platform data directory and honors `KD_DATA_DIR`.
The Rust API, C ABI and process interface share the core identity, registration,
password verifier and trust files: `identity.key`, `settings.toml` and
`known-peers.json`. One process owns a directory at a time. Use separate directories
for separate installations. Existing `embedding.json` and `embedding-peers.json`
are imported once under the directory lock and removed after successful persistence.
An older default installation under `embedding/` is moved to the shared directory
when its legacy state is present. Conflicting device identities or trust records
stop initialization and leave the conflicting source available for recovery.
`device_name` overrides the runtime brand name in registration and handshakes;
`brand` accepts `{ "product_name": "Example Support" }`. Names contain 1–128
printable UTF-8 bytes. `log` defaults to false and enables `log` notifications.

All `params` are objects; omitted parameters mean `{}`. Unknown parameter fields
are rejected. IDs may be strings, numbers or null. Omit `id` for a notification;
valid notifications never receive responses, including when their methods fail.
Batch arrays are unsupported. An input line is limited to 1 MiB. Invalid JSON in
a valid UTF-8 line produces a parse error, and the next line can still be
processed. Stdio also recovers after oversized input; socket framing errors
(including oversized lines or invalid UTF-8) end that connection. Requests
and events use bounded queues, with at most 64 concurrent calls; the caller must
keep reading output to avoid backpressure. Response and event order can vary.

```json
{"jsonrpc":"2.0","id":99,"method":"shutdown","params":{}}
{"jsonrpc":"2.0","method":"server.status","params":{"status":"stopped"}}
{"jsonrpc":"2.0","id":99,"result":{}}
```

Shutdown closes sessions, stops hosting, flushes output and exits even if stdin
remains open. EOF also stops the service. The server registration can remain
connected while hosting is stopped; `host.stop` prevents new hosted sessions.

## Hosting and approval

```json
{"jsonrpc":"2.0","id":2,"method":"host.start","params":{"one_time_password":true,"approval":"host","permissions":["view","input","chat"]}}
{"jsonrpc":"2.0","id":2,"result":{"one_time_password":"ABCDEFGH2345"}}
{"jsonrpc":"2.0","method":"approval.request","params":{"request_id":"a1","controller_name":"Example controller","controller_id":"987654321","fingerprint":"CCCC-CCCC-CCCC-CCCC-CCCC","sas":"123456","permissions":["chat"],"expires_at":1800000030000}}
{"jsonrpc":"2.0","id":3,"method":"approval.respond","params":{"request_id":"a1","approve":true,"permissions":["chat"]}}
{"jsonrpc":"2.0","id":3,"result":{}}
{"jsonrpc":"2.0","method":"session.started","params":{"session_id":"s1","peer_id":"987654321","peer_name":"Example controller","fingerprint":"CCCC-CCCC-CCCC-CCCC-CCCC","sas":"123456","permissions":["chat"],"direction":"incoming","path":"direct"}}
```

`approval` is required: `auto` authorizes after any configured password check,
`host` waits for the application's decision, and `deny` refuses access. A fixed
password and local approval are both required when both are configured. Supported
grants are `view`, `input`, `clipboard_read`, `clipboard_write`, `file_read`,
`file_write`, `chat`, `terminal`, `tunnel`, `audio`, `restart` and `privacy`;
hosting defaults to the capabilities
compiled into the binary. Local permissions are intersected with server policy
and the controller request. `host.start.file_root` optionally limits the remote
file namespace to one directory. `tunnel_localhost_only` defaults to true and
validates every resolved destination address before connecting. Server policy
can revoke active permissions and terminate individual sessions.

The approval event contains the intersection of requested and host-allowed
permissions. Responses may reduce this set, but cannot add permissions. Omitted
`permissions` retains that intersection. `approve:false` refuses access. Request
IDs are opaque strings and unique during the process lifetime. `expires_at` is a
Unix timestamp in milliseconds; requests expire after at most 30 seconds. A late,
duplicate or unknown response returns `not_found`. Compare SAS and fingerprints
on both devices before granting first-use access.

| Method | Parameters | Result |
| --- | --- | --- |
| `host.start` | Optional `password`, optional `one_time_password` (false), required `approval`, optional `permissions`, `file_root`, `tunnel_localhost_only` | `{}` or `{one_time_password}` |
| `host.stop` | `{}` | `{}` after incoming sessions close |
| `host.refresh_password` | `{}`; hosting must be active | `{one_time_password}` |
| `host.set_password` | Required `password`: UTF-8 string or null | `{}` |
| `sessions.list` | `{}` | Array of active incoming session objects |
| `sessions.disconnect` | `{session_id}` | `{}` after closure |
| `approval.respond` | `{request_id,approve,permissions?}` | `{}` |

Host password settings contain 1–4096 UTF-8 bytes. Fixed passwords persist as verifiers until
cleared with null. One-time passwords are ephemeral; refresh replaces the verifier
immediately, so the previous password fails. Successful use also rotates the
password and emits `host.password {one_time_password}`. Explicit refresh also emits this event. Protect RPC output because
these result/event payloads intentionally contain secrets; passwords are never
included in `log` events. Restarting hosting disables the previous one-time
password unless a new one is requested.

## Non-video controller sessions and Chat

```json
{"jsonrpc":"2.0","id":10,"method":"connect","params":{"peer_id":"123456789","password":"example password","path":"auto"}}
{"jsonrpc":"2.0","id":10,"result":{"session_id":"s2","sas":"123456"}}
{"jsonrpc":"2.0","id":11,"method":"session.chat.send","params":{"session_id":"s2","text":"Hello ✓"}}
{"jsonrpc":"2.0","id":11,"result":{}}
{"jsonrpc":"2.0","method":"session.chat","params":{"session_id":"s2","text":"Hello back"}}
{"jsonrpc":"2.0","id":12,"method":"session.close","params":{"session_id":"s2"}}
{"jsonrpc":"2.0","method":"session.ended","params":{"session_id":"s2","peer_id":"123456789","reason":"normal"}}
{"jsonrpc":"2.0","id":12,"result":{}}
```

`path` is `auto` (default), `direct`, or `relay`. Automatic connection prefers an
authenticated direct path, with a short direct preference window if relay wins
first. `connect` defaults to Chat permission. It additionally accepts a
`permissions` array containing any compiled grant, including `view`.
`connect_code`, `recording` and `view_only` select a guest authorization code,
private local recording path and local input suppression respectively. Hosting limits active and pending incoming connections to 16.

When the peer offers both fixed and one-time passwords, `connect` first tries
fixed authentication. Only a wrong-password result with both kinds offered
triggers one fresh connection using one-time authentication. Each authentication
attempt remains subject to the peer's shared rate limits.

No pixels are forwarded over RPC. Use the Web SDK directly in the host renderer
for a viewing session. Native HTTP discovery uses public-key pinning; browser
viewers still require browser-trusted TLS and secure WebSocket/WebTransport URLs.
Chat is bidirectional and encrypted; the application sends replies explicitly.
Session IDs identify individual connections, so two connections to the same
device have different IDs. They are valid only until the service exits.

The C SDK also exposes `session.input.send` through `kd_client_send_input`:

```json
{"session_id":"s2","event":{"type":"mouse_move","display_id":1,"x":100,"y":50}}
{"session_id":"s2","event":{"type":"mouse_button","button":"left","down":true}}
{"session_id":"s2","event":{"type":"wheel","dx":0,"dy":1,"unit":"line"}}
{"session_id":"s2","event":{"type":"key","code":"KeyA","down":false}}
{"session_id":"s2","event":{"type":"text","text":"Hello"}}
```

Pointer buttons are `left`, `right`, `middle`, `back`, or `forward`; wheel units
are `pixel` or `line`. Physical keys use supported W3C code strings. Coordinates
are display-local physical pixels; the application supplies the display ID from
its display inventory. Input requires a granted `input` permission and an
outgoing session.

Calls may run concurrently. When input or Chat order matters, wait for each
request's result before submitting the next one. A successful send result means
the encrypted message was written; it does not acknowledge application-level
processing by the remote host.

## Files, clipboard, terminals and forwards

Every method below includes `session_id` and controls an outgoing session.
Methods act on current grants, including policy revocation. Feature failures are isolated from the desktop session.
Rust applications that already own a clipboard may pass it to
`kd_sdk::embedding::serve_with_options`; the service forwards that adapter through
the same public hosting and connection options.
Disabled build capabilities return `unsupported` before starting an operation.

| Method | Additional parameters | Result |
| --- | --- | --- |
| `session.clipboard.set_enabled` | `enabled`: boolean | `{}` |
| `session.files.open` | `local_root`: existing local directory | `{}`; one queue per outgoing session |
| `session.files.list` | `path` (defaults to empty root) | Array of `{name,relative_path,kind,size,modified_unix_ms}` |
| `session.files.list_local` | `path` (defaults to empty root) | Same local entry format |
| `session.files.mkdir` | `path` | `{}` |
| `session.files.remove` | `path`, `recursive` (false) | `{}` |
| `session.files.rename` | `from`, `to` | `{}` |
| `session.files.upload` | `paths`, `target` (empty), `policy` (`ask`) | Job snapshot |
| `session.files.download` | `paths`, `target` (empty), `policy` (`ask`) | Job snapshot |
| `session.files.jobs` | None | Array of job snapshots |
| `session.files.pause` | `task_id` | `{}` |
| `session.files.resume` | `task_id` | `{}` |
| `session.files.cancel` | `task_id` | `{}`; partial files retained |
| `session.files.resolve_conflict` | `task_id`, `policy`, `apply_to_all` (false) | `{}` |
| `session.terminal.open` | `shell` (empty selects user default), `rows`, `columns` | `{terminal_id}` |
| `session.terminal.write` | `terminal_id`, `data`: array of bytes, at most 65536 | `{}` |
| `session.terminal.resize` | `terminal_id`, `rows`, `columns` | `{}` |
| `session.terminal.close` | `terminal_id` | `{}` |
| `session.forward.open` | `local_port` (0), `remote_host`, `remote_port` | `{forward_id,local_addr}` |
| `session.forward.close` | `forward_id` | `{}` |

File paths use `/` and are relative to the queue's local root or the host's remote
namespace. Upload and download `target` select a directory in the destination
namespace. Conflict policies are `ask`, `overwrite`, `skip` and `rename`.
An empty unrestricted remote root lists virtual entries; use their returned
`relative_path` values. File kinds are numeric protocol values: file 1, directory
2, symlink 3. A job contains `task_id`, `direction`, `sources`, `target`,
`total_bytes`, `done_bytes`, `bytes_per_second`, `state`, `conflict` and `error`.
States are `queued`, `running`, `paused`, `done`, `failed`, `conflict` and
`cancelled`. A conflict is null or `{conflict_id,path}`. Job updates are replacement
snapshots; refresh with `session.files.jobs` if necessary. Verify `state:"done"`
before presenting a transfer as completed.

Clipboard enabling starts authorized text, HTML, PNG and delayed file synchronization.
Disabling an unopened clipboard succeeds without opening a native clipboard.
Delayed clipboard files require the `files` build feature; compact builds
synchronize text, HTML and PNG. In full builds, clipboard file providers use
clipboard grants independently from ordinary file read/write grants. Turning synchronization off or losing grants
invalidates delayed providers. In-flight bytes cannot be recalled.

Terminal bytes preserve the shell encoding; decode them in the client. Grid sizes
are 1–65535. A terminal runs as the hosting process user. Explicit closure,
session termination or permission revocation releases its PTY. Forward listeners
bind IPv4 loopback; each accepted TCP connection opens a separate encrypted stream
and supports half-close. Up to 16 terminals and 16 forwards can be held per RPC
session. Session closure releases their handles and stops file queues.

```json
{"jsonrpc":"2.0","id":20,"method":"session.files.open","params":{"session_id":"s2","local_root":"data/transfers"}}
{"jsonrpc":"2.0","id":21,"method":"session.files.upload","params":{"session_id":"s2","paths":["example.txt"],"target":"","policy":"ask"}}
{"jsonrpc":"2.0","method":"session.files.jobs","params":{"session_id":"s2","jobs":[{"task_id":1,"direction":"upload","sources":["example.txt"],"target":"","total_bytes":100,"done_bytes":100,"bytes_per_second":1000,"state":"done","conflict":null,"error":null}]}}
```

## Desktop assistance

| Method | Parameters | Result |
| --- | --- | --- |
| `session.audio.set` | `session_id`, `enabled`, optional `volume` (0 through 1) | `{}` |
| `session.privacy.set` | `session_id`, `enabled`, optional `block_input` | `{}` |
| `session.power` | `session_id`, `action` (`lock`, `logout`, `restart`), optional `reconnect` and `timeout_seconds` | `{}`, or new session ID and SAS after reconnect |
| `host.permissions.set` | Incoming `session_id`, replacement `permissions` subset | `{}` |
| `session.view_only.set` | Outgoing `session_id`, `enabled` | `{}` |
| `session.recording.set` | Outgoing `session_id`, `path` (null stops optional recording) | `{"path":"…"}` on start with the negotiated container extension, `{}` on stop |
| `host.discovery.set` | `enabled` | `{}` |
| `lan.discover` | Optional `seconds` (default 3, maximum 60) | Unverified device hints |
| `wake` | `device_id`, optional `mac` and UDP `destination` | `{}` |
| `guest.create` | `device_id`, owner/admin `token`, `scopes`, `ttl_seconds` | Guest link metadata |

Current host grants authorize audio, privacy and power. Host permission updates
are bounded by the initial grant set and local/server policy. View-only releases
held input without changing host grants. Reconnect repeats authentication and
checks the previous identity; a one-use guest code is not reused. Mandatory
recording cannot be stopped. LAN hints still require authenticated identity
verification. Wake sends a local magic packet without proving hardware startup.

## Events

Every event is a JSON-RPC notification with `method` and object `params`.

| Event | Parameters |
| --- | --- |
| `server.status` | `status`: `online`, `offline`, or `stopped`; optional `reason` |
| `approval.request` | `request_id`, controller identity/name, `fingerprint`, `sas`, `permissions`, `expires_at` |
| `session.started` | `session_id`, `peer_id`, `peer_name`, `fingerprint`, `sas`, granted `permissions`, `direction`, `path` |
| `session.ended` | `session_id`, `peer_id`, `reason` |
| `session.audio` | `session_id`, decoded-frame `sequence` |
| `session.waiting_restart` | `session_id`, `peer_id` |
| `session.feature_error` | `session_id`, diagnostic `message` (also emitted as `session.error`) |
| `session.events_lagged` | `session_id`, missed feature-event `count`; refresh session state |
| `session.chat` | `session_id`, `text` |
| `session.permissions` | `session_id`, complete current `permissions` array |
| `host.password` | `one_time_password` after rotation |
| `session.clipboard` | `session_id`, protocol `format` name, `received` |
| `session.files.jobs` | `session_id`, replacement `jobs` array |
| `session.terminal.data` | `session_id`, `terminal_id`, raw byte array `data` |
| `session.terminal.ended` | `session_id`, `terminal_id`, `exit_code` (null if closed without an exit result) |
| `session.forward.started` | `session_id`, `forward_id`, `local_addr` |
| `session.forward.ended` | `session_id`, `forward_id`, optional `reason` |
| `session.error` | `session_id`, diagnostic `message` |
| `log` | `level`, `message`; only when initialization enables logging |

Paths in events are `direct`, `relay-quic`, or `relay-ws`. A normal authenticated
close has `reason:"normal"`; other reasons are diagnostic strings. Failed or
refused attempts do not emit `session.started`. Registration/reconnection status
is independent of whether hosting is enabled.

## Errors

```json
{"jsonrpc":"2.0","id":10,"error":{"code":-32003,"message":"authentication failed","data":{"code":"wrong_password"}}}
```

Use `error.data.code` for application behavior, with the same names as `KdError.code`.
Messages are English diagnostics and are not stable identifiers.

| Number | Meaning / application name |
| --- | --- |
| -32700 | Parse error |
| -32600 | Invalid request object |
| -32601 | Method not found |
| -32602 | Invalid parameters |
| -32603 | Internal serialization error |
| -32000 | Invalid initialization/hosting state (no `data.code`) |
| -32001 | `offline` |
| -32002 | `not_found` |
| -32003 | `wrong_password` |
| -32004 | `rejected` |
| -32005 | `timeout` |
| -32006 | `peer_key_changed` |
| -32007 | `server_key_mismatch` |
| -32008 | `rate_limited` |
| -32009 | `network` |
| -32010 | `unsupported` |
| -32011 | `exists` |

Peer key changes are refused without replacing the cached key. The interface does
not provide an automatic key-reset switch. Resolve a changed identity with the
device owner before changing trust through installation management.

## Local sockets

Stdio is the default and requires no listener. `--socket` serves one connection,
using the same NDJSON protocol, and exits after its EOF or shutdown.

```sh
socket_dir=$(mktemp -d)
target/debug/kubedesk-sidecar --socket "$socket_dir/device.sock"
```

On Unix the existing parent directory must be private (mode 0700); the socket has
mode 0600. An existing socket is never replaced. A clean exit removes the socket;
after a crash, remove the stale socket only after confirming its process is gone.
On Windows pass a local named-pipe path such as `\\.\pipe\kubedesk-example`.
When launching the console executable from Node/Electron, set `windowsHide:true`
and pipe stdin/stdout so the host controls console visibility and RPC handles.
The first-instance check prevents replacing an existing pipe, remote clients are
rejected, and a protected ACL grants access to the owner and Local System.
Socket transports contain the same secrets as stdio and are for the owning host.

## C ABI

`kd-sdk` builds `rlib`, `cdylib`, and `staticlib`. The generated public header is
[`kubedesk.h`](../crates/kd-sdk/include/kubedesk.h); `kd_abi_version()` returns 1.
Regenerate it using `just sdk-header` with cbindgen installed. Build the SDK with
`cargo build -p kd-sdk`; the native output is `libkd_sdk.a` and a platform dynamic
library under `target/debug/`.

1. Create an opaque handle with `kd_client_create(false)` on the main thread.
2. Register one event callback and submit initialization JSON with a request ID.
3. Call `kd_client_poll` regularly on that same thread, outside a Tokio runtime.
4. Submit hosting, connection, password, feature, input and close operations. Return 0 means
   queued; JSON-RPC result/error objects arrive asynchronously in the callback.
5. Submit shutdown, keep polling until complete, then destroy on the creating
   thread after other external calls finish.

`kd_client_request` supports every method in this document, with the same results
and notifications. Convenience entry points include `kd_client_files_open`,
`kd_client_clipboard_set_enabled`, `kd_client_terminal_open` and
`kd_client_port_forward_open`. They accept the same JSON parameter objects.

The callback runs on one internal library thread. It may submit requests, including
from within the callback, but may not poll or destroy. Replacing a callback may
leave one old invocation in progress. Keep callback code/context alive until
destruction returns; destroy joins the callback thread. Main-thread polling keeps
native capture/cursor/input objects on their owning thread and pumps the macOS
run loop. A poll accepts 0–1000 milliseconds; use short intervals in UI loops.
The interval controls idle waiting; native setup and password derivation can
make a call take longer.
The synthetic test option `kd_client_create(true)` replaces desktop capture and
input without changing authentication or transport.

All strings are UTF-8. Input strings are borrowed for the call; event JSON is
borrowed until the callback returns. `kd_last_error` returns an owned string,
released only with `kd_string_free`; null is accepted by the free function. A
null client passed to `kd_last_error` retrieves the current thread's creation
error. Asynchronous errors preserve `error.data.code`. Immediate argument/queue
errors return -1; `kd_last_error` then contains the diagnostic. Poll returns 0
while running and 1 after shutdown. Null destroy is accepted; other client
pointers must refer to live handles.

[`examples/c-host`](../examples/c-host/README.md) includes a C11 program, a `cc`
static-library build script and a run script. It initializes against a local
server, starts hosting from the callback, prints events and shuts down cleanly.

## Platform integration and quick assistance

When a macOS host application launches the sidecar, Screen Recording and
Accessibility permissions are attributed to the host App; system permission
dialogs show the host application's name. Test the signed host application in
its final launch arrangement. Capture and input start only after authorization.
The application owns permission guidance, approval UI and active-session UI.

Quick assistance can use a temporary data directory and one-time password, then
delete that directory after the process exits. Without a system service it cannot
operate UAC prompts or the lock screen, and cannot reconnect after a restart.
The default persistent data directory is retained until the host removes it.

## Build capabilities

`kd-core`, `kd-session`, `kd-sdk` and `kd-sidecar` expose `screen`, `input`,
`clipboard`, `files`, `terminal`, `tunnel`, `codec-platform`, `codec-av1`,
`audio`, `assist`, `recording` and `agent`.
Defaults enable all of them. `screen` includes capture and VP8/VP9; optional
platform hardware codecs and AV1 are selected separately. Features propagate to
the shared core/session implementation. Disabled channels and feature flags are
absent from Hello; API/RPC requests for a disabled capability return `unsupported`.
`audio` includes native audio and Opus; `assist` includes power/privacy, LAN,
Wake-on-LAN and guest links; `recording` includes local video storage. Their
implementations are removed when disabled. Chat, host permission updates,
view-only and session control are always available. `agent` includes the Rust
SDK's structured automation APIs and encrypted Agent dispatcher. Omitting it
removes their implementations and accessibility dependency. Automation requires
explicit host opt-in at runtime; clients use the Rust SDK or CLI MCP entry point.

```sh
cargo build -p kd-sidecar --profile release-small --no-default-features --features screen,input,clipboard
cargo build -p kd-sidecar --profile release-small --all-features
just sidecar-size
```

## 体积

The size command retains `light-kubedesk-sidecar` and `full-kubedesk-sidecar`
under `target/sidecar-size/` and prints executable, linked native codec library and combined uncompressed
byte counts. Native library inventories are saved alongside the binaries on
macOS and Linux. System libraries and frameworks are excluded; static codecs are
already counted inside the executable. Other platforms report executable counts.
Both use `release-small`; the compact selection includes screen, input and clipboard
with VP8/VP9. The full selection additionally includes files, PTY, tunnel,
platform hardware codecs, AV1, audio, assistance and recording. The combined counts describe the required program and native codec files;
signing, archive compression, installation metadata and library path relocation
are separate packaging steps.

Reference measurements on macOS arm64 with Rust 1.94.1, libvpx 1.16.0 and
dav1d 1.5.3, with audio, assistance and recording omitted from both selections:

| Selection | Executable bytes | Native codec bytes | Combined bytes |
| --- | ---: | ---: | ---: |
| Screen, input, clipboard; VP8/VP9 | 4,246,320 | 1,754,480 | 6,000,800 |
| Screen, input, clipboard, files, terminal, tunnel, platform codecs, AV1 | 4,622,400 | 2,548,560 | 7,170,960 |

The compact executable is 8.1% smaller; the combined files are 16.3% smaller.
Both link `libvpx.12.dylib` (1,754,480 bytes). The larger reference build additionally links
`libdav1d.7.dylib` (794,080 bytes) and the system VideoToolbox framework.
