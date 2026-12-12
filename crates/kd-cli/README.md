# Desktop command line

Build with `cargo build -p kd-cli`. The executable is `kubedesk`.

```sh
kubedesk --print-build-config
kubedesk --data-dir data/host info --server http://example.com:8080
kubedesk --data-dir data/host serve --server http://example.com:8080 --id device-one --one-time --approve prompt
kubedesk --data-dir data/viewer connect device-one --server http://example.com:8080 --password 'example password' --duration 10 --json
kubedesk --data-dir data/viewer connect device-one --server http://example.com:8080 --view
kubedesk --data-dir data/echo echo --server http://example.com:8080 device-one --password 'example password'
kubedesk files ls device-one --server http://example.com:8080 --password 'example password'
kubedesk files put device-one ./example.txt home --policy overwrite --server http://example.com:8080 --password 'example password'
kubedesk files get device-one home/example.txt ./downloads --server http://example.com:8080 --password 'example password'
kubedesk term device-one --server http://example.com:8080 --password 'example password'
kubedesk forward device-one -L 8080:localhost:80 --server http://example.com:8080 --password 'example password'
kubedesk chat device-one --server http://example.com:8080 --password 'example password'
kubedesk clip device-one --server http://example.com:8080 --password 'example password'
kubedesk annotate device-one --server http://example.com:8080 --duration 30
```

Use `serve --pattern --approve auto` for synthetic capture and no-op input.
`serve --listen 127.0.0.1:5000` also enables fixed-port offline connections through
the SDK. `--approve deny` refuses every request; `prompt` requires an interactive
terminal, prints the controller identity and SAS, and waits for y/n. A configured
password and approval must both succeed. Ctrl-C closes sessions and releases input.

`connect --path auto|direct|relay` selects the connection policy. Auto allows a
300 ms preference window for direct after relay completes Noise. Headless runs
default to ten seconds and print one sample per second plus a final summary;
`--json` produces JSON lines on stdout, while trust notices and logs use stderr.
Summary `received_frames` counts delivered frames. `decoded_frames`, fps, bitrate
and RTT come from the latest session measurement and may trail by one sample.

`--proxy socks5://user:pass@example.com:1080` or
`--proxy http://example.com:3128` applies to outgoing discovery, API, and
WebSocket traffic. A proxy session uses the server relay. For HTTP Basic
authentication, supply credentials in the HTTP proxy URL as well.

`--view` uses a CPU window with aspect-preserving scaling and black bars. It runs
until the window closes, unless `--duration` is supplied. Pointer coordinates refer
to the remote physical pixels; black bars do not generate clicks. Physical keys
use mapping mode; IME commits use text input. Losing focus releases held keys and
buttons. The title shows the selected path, frame rate and SAS. Input queue
overload closes the session so the host can release its held input.

`measure --gpu-decode` requests D3D11 output on the first hardware adapter on
Windows and IOSurface output on macOS. It discards decoded frames in the session
and is mutually exclusive with `measure --view`.

```sh
kubedesk measure device-one --server https://example.com --gpu-decode --codec h265
```

The JSON `decode_path` gives the most recent decoded sample's output storage
(`d3d11`, `iosurface`, or `cpu`). `decode_fallback_reasons` lists observed reasons
for CPU output after a GPU request. `latency_ms.receive_to_decode_by_path` gives
separate distributions for all observed paths. D3D11 timing includes the
NV12-to-BGRA conversion and waits for GPU completion.

The first server connection displays its fingerprint and the discovery risk before
pinning it. Compare through a trusted channel. A changed peer key is refused;
only use `--accept-new-key` after independently verifying the replacement.

`RUST_LOG` controls diagnostics (default info); `--log-file` appends structured
text diagnostics. One-time passwords are printed as explicit host events, and
fixed-password arguments may be visible to local process inspection. For native
macOS hosting, grant Screen Recording and Accessibility to the signed executable.
The host remains on the main thread with CFRunLoop pumping; Tokio handles network
I/O on worker threads. The viewer keeps winit on the main thread and network work
on a separate thread. Linux window support currently uses X11.

Feature commands reuse the headless connection and authentication flow and request
only the relevant grants. `serve --permissions view,input,clipboard,file,chat`
limits local grants; `--file-root ./shared` confines remote file access.
File paths returned by `files ls` use `/` and are relative to the authorized root.
An unrestricted host lists virtual roots first, including `home` when available.
Conflicts accept `--policy ask|overwrite|skip|rename`; ask needs terminal input.
Interrupted transfers retain `.kdpart` files for validated resumption.

`term` enters raw mode for interactive input; Ctrl-] disconnects locally and
Ctrl-C goes to the remote shell. `--shell powershell.exe` selects PowerShell;
`--command 'echo hello'` runs a command and exits. `forward` always binds
127.0.0.1; the host defaults to loopback destinations, unless its operator uses
`serve --tunnel-anywhere`. Server policy must permit terminal/tunnel access too.
`forward` and `clip` accept `--duration` for bounded runs. Clipboard synchronization
stays enabled until the command ends. Images remain PNG and files are fetched
on demand. `chat --message 'hello'` sends one line and waits for a reply; the
diagnostic host echoes by default, or uses `--no-chat-echo` for application chat.


## Assistance commands

```sh
kubedesk audio device-one --server https://example.com --volume 0.5 --duration 30
kubedesk privacy device-one --server https://example.com --duration 30
kubedesk lock device-one --server https://example.com
kubedesk logout device-one --server https://example.com
kubedesk restart device-one --server https://example.com --timeout 180
kubedesk connect device-one --server https://example.com --view-only --record session --audio
kubedesk record device-one session --server https://example.com --duration 30
kubedesk discover --seconds 3
kubedesk connect device-one --lan
kubedesk connect device-one --direct 192.0.2.1:5000
kubedesk wake device-one --mac 02:00:5e:10:00:01 --destination 192.0.2.255:9
kubedesk guest device-one --server https://example.com --scopes view,chat --ttl 300
kubedesk join 'kubedesk://guest?server=https%3A%2F%2Fexample.com&id=device-one&code=example'
```

`guest` takes its owner/admin token from `KD_API_TOKEN` or `--token`. Treat the
resulting URL as a credential. `serve --discover` advertises public identity hints;
`serve --recording-required` requires cooperating controllers to record.
Windows privacy can add `--block-input` when the host has sufficient privileges.

`connect --record` and `record` save WebM for VP8, VP9 and AV1, or fragmented
MP4 for H.264 and H.265. The negotiated codec sets the extension, including
when you supply one. The CLI prints the saved paths. A display, resolution or
codec change starts a new numbered file such as `session-2.webm`. Add
`--audio` to include the host's authorized Opus audio without playing it locally.

A running `serve` accepts stdin commands: `approve <request-id> yes|no`,
`agent-approve <approval-id> yes|no` for a local Agent confirmation,
`permissions <session-id> <comma-separated-grants>`, and
`chat <session-id> <text>`. Session IDs are printed on connection. Permission names
include view, input, clipboard-read, clipboard-write, file-read, file-write, audio,
restart, privacy, chat, terminal, tunnel and agent. `clipboard` and `file` select both
of their directions. An empty grant list revokes all. Re-granting remains bounded
by the original request and configured policy.
## Agent commands and MCP

Set `KD_SERVER` to the server's HTTPS URL and `KD_AGENT_TOKEN` to an agent token
issued by that account. Literal loopback HTTP is supported for local development.
The token needs `devices:read` for inventory and `sessions:create` for connections;
its device restrictions still apply. An optional `KD_AGENT_PASSWORD` supplies the
host's existing password factor. Keep credentials in the environment or a secret
store instead of command history.

```sh
kubedesk devices --json
kubedesk exec device-one --json -- /bin/sh -c 'printf hello'
kubedesk screenshot device-one -o screen.png
kubedesk windows device-one --json
kubedesk ui-tree device-one --window 'Editor' --json
kubedesk ui-click device-one --window 'Editor' --name Save --role button --json
kubedesk type device-one 'Hello' --json
kubedesk mcp
# Equivalent executable:
kubedesk-mcp
```

`files`, `forward` and `term` also accept `--agent-token` or `KD_AGENT_TOKEN`.
The graphical viewer uses ordinary desktop authentication. Agent input uses the
acknowledged Agent channel, so coordinate operations can report a pause.

MCP uses newline-delimited JSON-RPC 2.0 on stdin/stdout. Logs and trust notices go
to stderr. Initialize before calling `tools/list` or `tools/call`. Call `connect`
with `device_id`, then use the returned `session_id` for operations. File tools
use `local_path`/`remote_dir` for upload and `remote_path`/`local_dir` for download.
Port forwards return a `forward_id`, which `port_forward_close` consumes.
Screenshot tools return PNG image content and separate patch/display metadata.
Other results are available as text and in `structuredContent.result`.

The host opts in with `serve --allow-agent`. The server's effective policy must
also enable agent access. The default host confirms exec, terminal, uploads,
directory creation, port opening and control actions individually. Coordinate input
uses the human-activity latch and an explicitly confirmed hand-back. The local terminal
must be interactive to approve. `--agent-confirm` sets the method list; privileged
execution and `agent.resume` always require local confirmation. A persistent host
status notification identifies agent activity; Ctrl-C stops hosting.

```sh
kubedesk serve --server https://example.com --id device-one --allow-agent
# Linux: supervised Xvfb, window manager and private session bus.
kubedesk serve --server https://example.com --id device-one --allow-agent --isolated
```

Xvfb, openbox and dbus-run-session must be installed for `--isolated`. This creates
a separate desktop, rather than an OS security sandbox. Windows returns an
explicit unsupported result for this option.

Commands use an exact argument array: choose a shell explicitly when shell syntax
is needed. Output is UTF-8 with replacement of invalid bytes, capped separately
for stdout/stderr, with exit status, timeout and truncation flags. Execution is
synchronous; use `term` for interactive output. A screenshot's `since` frame ID
requests a delta. A missing/expired baseline or layout change returns a full PNG;
unchanged frames return no patches. Retained control IDs are session-local and
become stale after a new tree/search snapshot. Name-based clicking rejects
ambiguous matches.


`annotate` draws a diagonal on a Windows or macOS host with annotation permission.
Use `--display` to select a session display ID or omit it to use the primary display.
`--fade-after-ms` sets the delay before the line fades. The ink is cleared when
the connection ends.

A headless connection can read one collaboration command per line with
`connect --collab-script -` (standard input) or `--collab-script FILE`.
Each output line is JSON with an `event` name and `data`. Add an `id` to
commands to correlate them with `result` events. A `ready` event includes the
initial display geometry, display IDs, and the availability of presence, shared ink,
group chat and voice.

- `move` takes `x` and `y` in display pixels. `click` clicks the current or
  saved pointer. Use `button` with `down` for separate transitions.
- `key` takes a physical `code` such as `ShiftLeft` and a Boolean `down`.
- `request`, `cancel_request`, `give_back`, `lock`, and `unlock` take no arguments.
  `answer` takes `participant_id` and `accept`.
- `select_display` takes a `display_id`. Pass the same field to `move` to address
  another display. `wait_frame` reports the display and timestamp of the next frame.
- `pointer` and `signal` take normalized `x` and `y`. `hide` removes the
  collaboration pointer. Read `holder_display_id` in `presence` for the
  operator's display and `holder_position` events for real cursor motion.
- `clipboard` takes `enabled`.
- `lock_screen` requests a lock of the host desktop. It requires the `restart`
  permission and, with multiple controllers, control of the desktop.
- `annotation_start` takes normalized `x` and `y`, a packed `rgba` color and an
  optional `fade_after_ms`. Send a `points` array with `annotation_points` and
  finish with `annotation_end`. The `annotation` stream includes author and
  stroke IDs. Its snapshots replace the current set of strokes.
- `annotation_clear_mine` clears this controller's ink.
  `annotation_clear_all` requires control of the desktop.
- `chat` takes `text`. Modern connections report the join boundary and
  attributed `group_chat` messages. Legacy connections report plain-text
  `chat` events. A hosting CLI can write to the group with `group-chat TEXT`.
- Set `--voice-output FILE` and optionally `--voice-tone HZ` to test group voice
  with a synthetic microphone and record playback to WAV. Use `voice_call`,
  `voice_mute` with `muted`, and `voice_hang_up` to control the call. On the
  host, `voice-mute-participant DESKTOP_ID PARTICIPANT_ID` mutes a remote
  microphone. `voice-join-local DESKTOP_ID` joins the current group call with
  local audio devices. `voice-leave-local DESKTOP_ID` removes the local user.
- `close` ends the session. Add `--legacy-presence` to connect without the
  collaboration capabilities.

A successful input result means the command was sent. The host's control
state and notices show whether it was injected or became a signal.
