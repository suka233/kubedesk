# Rust SDK

The SDK exposes application handles, events and owned video frames. Transport,
Noise, authentication drivers and platform factories remain implementation details.
The `unstable-internal` feature exposes lower-level integrations explicitly.

The last successfully registered server is remembered, so offline inspection can
recover the device ID and server pin without another address argument. An explicit
empty `server("")` disables server discovery for direct-only hosting.

```rust,no_run
use kd_sdk::{Approval, HostOptions, KubeDesk};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    kd_sdk::run(async {
        let device = KubeDesk::builder()
            .data_dir("data/device")
            .server("http://example.com:8080")
            .build()?;
        let mut host = device.host(HostOptions {
            approval: Approval::Prompt,
            ..Default::default()
        }).await?;
        // Consume host.next_event(); answer ConnectionRequest with host.approve().
        host.stop().await
    })??;
    Ok(())
}
```

| API | Purpose |
| --- | --- |
| `KubeDesk::builder().build()` | Configure storage, server, manual pin and UDP bind |
| `host(HostOptions)` | Register, serve, emit approval and lifecycle events |
| `HostHandle::approve` / `set_password` / `stop` | Authorize, update verifier, close |
| `connect(id, ConnectOptions)` | Race paths, verify identities and authenticate |
| `connect_direct(addr, expected_key, options)` | Offline QUIC plus Noise and TOFU |
| `RemoteSession::next_frame` | Latest decoded frame, without a presentation backlog |
| `send_input` | Ordered pointer, physical W3C code, wheel and committed text |
| `displays` / `select_display` / `request_quality` | Remote display and quality control |
| `send_chat` / `recv_chat` | Authenticated encrypted Chat |
| `statistics` / `peer` / `close` | Selected path, measurements, SAS and Close/echo |
| `VideoFrame::i420_planes` / `strides` / `frame_bgra` | Borrow pixels or prepare CPU display |

`run` supplies a LocalSet and a multithread Tokio runtime. Invoke it on the process
main thread for native hosting; on macOS it also pumps CFRunLoop. Hosts with an
existing UI runtime can integrate their own main-thread LocalSet. Always call
`close`/`stop` before releasing handles when normal completion is required.

First-use server notices must show the fingerprint and explain the risk of
intercepted discovery. Prefer an independently verified `server_key` for unattended
use. A `ConnectDelegate` presents SAS and decides whether a changed peer key may be
accepted. Changes default to refusal. Compare SAS on both devices for first use.
Events are bounded; `EventsLagged` means old events were missed, not that access
was approved. Approval requests expire if the application does not respond.

One-time passwords arrive through `HostEvent::OneTimePassword` and refresh after
successful use or `HostHandle::refresh_one_time_password`.
`set_one_time_password_length` rotates to a selected length without closing
sessions. `has_fixed_password` reads the authoritative verifier state.
`approve_permissions` selects a requested grant subset; requests include an
absolute local deadline. `disconnect_session` targets the real session ID,
including offline sessions. Fixed verifiers persist until explicitly cleared.
All feature operations check the current grant set. `HostOptions.policy` bounds
local authorization; server policy may restrict it further.

| API | Purpose |
| --- | --- |
| `RemoteSession::files(local_root)` | Local-rooted browsing and resumable file queue |
| `FileTransfer::list_remote` / `list_local` / `remote_home` / `local_home` | Browse protocol-relative paths, using `/` on both sides |
| `upload` / `download` / `pause` / `resume` / `cancel` | Queue and control file batches; partial files survive interruption |
| `resolve_conflict` / `jobs` / `current_jobs` / `subscribe` | Conflict decisions, job snapshots and byte progress |
| `mkdir_remote` / `remove_remote` / `rename_remote` | Authorized remote directory operations |
| `set_clipboard_enabled` | Explicit bidirectional synchronization, with deferred file fetching |
| `features().subscribe()` | Chat text, clipboard format events and diagnostics |
| `HostHandle::send_chat(session_id, text)` | Send text from the controlled side |
| `open_terminal(shell, rows, columns)` | PTY `read`, `write`, `resize` and `close` |
| `open_port_forward(local_port, host, port)` | Loopback listener; zero allocates a port; drop stops forwarding |
| `session_id` / `wait_closed` | Identify and observe a session |

Clipboard access starts only after explicit enable. Text and HTML remain text;
images use PNG. File offers carry descriptor indices and fetch contents when the
native consumer opens their provider. Inject `Clipboard` through hosting or
connection options when the application owns clipboard access. Native clipboard
methods run on blocking workers; macOS still needs its main run loop.

An empty terminal shell uses the current user's login shell on Unix and cmd.exe
on Windows. A shell executable such as powershell.exe can be selected explicitly.
The host process supplies the user identity. Tunnels validate resolved IPs before
connecting and default to loopback destinations. Terminal and tunnel grants must
also be enabled in server policy when using a server-managed session.

## C and process integration

The crate also produces a static library and a platform dynamic library. The
generated [C header](include/kubedesk.h) exposes an opaque client, asynchronous
requests, JSON event callbacks, ordered input and owned error strings. Create and
poll the client on the process main thread for native hosting; callbacks run on
one library thread and may submit further requests. Release returned strings with
`kd_string_free` and stop/destroy the client before releasing callback context.

The [C example](../../examples/c-host/README.md) links the static library with `cc`.
The [integration reference](../../docs/sidecar-jsonrpc.md) documents request JSON,
events, error codes, storage, thread ownership and platform permissions. The same
application service powers the process sidecar and C interface; existing Rust
handles and option signatures are unchanged.

## Permissions and software updates

`permissions::check` queries the calling process's screen-recording and
accessibility permissions. On macOS call it in the signed host helper bundle;
an application's own grants say nothing about a separately identified helper.
`permissions::request` requests the selected permission and opens its System
Settings pane. Missing accessibility keeps the host view-only.

`updates::Updater::from_build` uses the brand's `update_channel_url` and optional
base64 `update_public_key`. `check` verifies the detached Ed25519 signature
before parsing JSON; `download` accepts only authenticated metadata and checks
size/SHA-256. `CHECK_INTERVAL` is six hours; the embedding application's scheduler
checks on startup and at that interval. It must present the update, quiesce every
session owner and call `updates::install` only on an explicit user action.
`HostHandle::stop_if_idle` refuses active/authenticating host sessions and stops
new acceptance before returning. `install` verifies the installer again, starts
a detached platform worker, and requires the embedding app to exit normally.
The macOS installation directory must be writable by the current user.

The additive C API uses `kd_updater_create`, `kd_updater_request` and
`kd_updater_destroy`. Request operations are 0=embedded configuration, 1=check,
2=download, 3=install. Responses are owned JSON strings released with
`kd_string_free`; check/download are blocking worker-thread operations.
The opaque handle serializes requests. Destroy only after all requests finish.
An install request includes the caller's current active-session count, which
must be zero. The caller must also prevent new sessions during handoff.

Call `kd_update_lock_sessions(true)` in the session-owning SDK library before
handoff; it atomically refuses while a viewer/host session or connection attempt
is active. Once it succeeds, new connections are rejected. Pass false to resume
after a cancelled or failed handoff. Independently running helpers need their
own idle pause before replacement.

## Desktop assistance

`RemoteSession` exposes `set_audio_enabled`, `set_audio_volume`, `set_privacy`,
`power`, `set_view_only`, `start_recording` and `stop_recording`. Operations use
current host grants. Entering view-only releases held remote input. The host can
replace grants with `HostHandle::set_session_permissions`; explicit grants remain
bounded by local/server policy, the controller request and guest scopes.

`KubeDesk::restart_and_reconnect` reports `ConnectDelegate::waiting_restart`,
waits for the old session to end and connects again using the same persistent
identity. `restart_and_reconnect_to` can also pin a direct endpoint or rediscover
a LAN device. A restart requires the host's `restart` permission and startup service.
The fresh session repeats authentication and approval. Identity changes and
rejected authentication stop reconnection. Recording resumes in a new file.

When `RemoteSession::connection_lost` is true, neither side ended the session.
`KubeDesk::reconnect_lost_session` reopens it without asking anyone, for example
after a phone was suspended. The host keeps the authorization for 10 minutes.

Pass `ConnectOptions::recording` to prepare a private recording destination before
authentication. `HostPolicy::recording_required` and server `recording: always`
require a prepared destination and prevent stopping recording during the session.
When a host adopts a mandatory recording policy, existing sessions reconnect
under the new policy.

The recorder stores VP8, VP9 and AV1 as WebM and H.264 and H.265 as fragmented
MP4. Video keeps its original compression and timing. Authorized remote audio
is saved as Opus when enabled. `enable_recording_audio` starts audio capture for
an active recording without opening a local playback device. A codec, display
or resolution change starts the next numbered file on a keyframe.

`start_recording` returns the destination with the corrected extension.
`recording_path()` gives the current destination, `SessionEvent::RecordingSegment`
reports when each file opens, and `recorded_paths()` lists the files after
`stop_recording` or `close`. Files first appear when a keyframe arrives.
Completed clusters and fragments can be played after an interruption. Choose
a private destination for the local files.

`HostHandle::set_lan_discovery` is opt-in. `discover_lan` returns untrusted hints;
`connect_lan` uses direct Noise/TOFU and compares the proven identity with the
hint. Device MAC metadata is learned inside encrypted sessions and persisted for
`wake`. Wake emits a local magic packet; it does not prove the device powered on.

Owners/admins can call `create_guest_link` with an API token, TTL and scopes.
`GuestTarget::parse` extracts a link's server and target; configure a handle for
that server and call `connect_guest`. Codes are consumed once at rendezvous,
including when local approval later refuses. Host password and confirmation
policy still apply. Scope names include view, input, clipboard, file, audio,
restart, privacy, chat, terminal and tunnel.

## Build capabilities

Default builds enable `screen`, `input`, `clipboard`, `files`, `terminal`,
`tunnel`, `codec-platform`, `codec-av1`, `audio`, `assist`, `recording` and `agent`.
Disable defaults and select the required features for compact integrations.
`audio` includes native capture/playback and Opus; `assist` includes power,
privacy, LAN discovery, Wake-on-LAN and guest links; `recording` includes local
encoded-video storage. Disabled capabilities omit their implementations and
native dependencies. Their RPC methods return `unsupported`. Host permission
updates and local view-only controls remain available in compact builds. `agent`
includes structured automation, its local policy and audit dispatcher. Omitting
it removes the Agent Rust APIs, channel implementation and accessibility dependency.

## Structured agents

`AgentClient::new(desk, server_url, token)` lists visible devices and creates
single-use server authorization codes for `connect`. It uses the same
`RemoteSession` as ordinary SDK connections. `RemoteSession::agent_call(method,
params)` sends one acknowledged, encrypted Agent request and returns an
`AgentReply` with an explicit status. `ExecOptions` and `ExecResult` describe the
bounded argv-based command interface. Files, terminals and forwards retain their
existing SDK handles and are authorized/audited on the device when the session is
an agent session.

A host sets `HostOptions.agent.enabled`. Runtime access defaults to disabled even
when the `agent` build feature is enabled. Subscribe to
`HostHandle::agent_events()` before accepting automation: display a persistent
indicator from `Started` until `Stopped`, provide a stop control using
`disconnect_session`, and render each `Confirmation` with its exact method and
arguments. Resolve that local human decision using `confirm_agent_action`.
Unobserved indicators, expired decisions and confirmation timeouts deny access.
`agent.resume` always asks for local human hand-back, even when ordinary method
confirmations are disabled. Coordinate input never automatically resumes.

`AgentPolicy.controls_while_paused` controls accessibility actions during a human
handoff. Native control actions do not synthesize pointer movement. Hardware
monitor failure latches coordinate input off. Windows correlates session input
ticks with low-level hooks; uncorrelated input pauses without being labelled as
hardware. On X11, external pointer movement
also conservatively pauses automation, including another client's XTest movement;
own acknowledged pointer operations refresh the observation baseline.

Local `agent-audit.jsonl` records attempts and outcomes. Command arguments and typed
text are summarized without retaining their contents by default. Setting
`retain_output` additionally writes method results, including PNGs and command
output, to private `agent-output.jsonl`. Server audit contains action metadata;
raw method results stay on the device. Audit writes precede effects. Failure to
report completion is an indeterminate delivery outcome, so inspect local audit
before repeating a mutating operation. Persistent logs require host-managed
rotation.
