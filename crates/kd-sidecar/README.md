# JSON-RPC assistance methods

The process uses `kd-sdk::embedding`; initialize before calling methods. Session
IDs come from the shared SDK session lifecycle. Subscribe to permission and feature events and refresh
state after `session.events_lagged`.

| Method | Parameters |
| --- | --- |
| `session.audio.set` | session_id, enabled, optional volume (0 through 1) |
| `session.privacy.set` | session_id, enabled, optional block_input |
| `session.power` | session_id, action (lock/logout/restart), optional reconnect, timeout_seconds |
| `session.view_only.set` | session_id, enabled |
| `session.recording.set` | session_id, path (null stops optional recording) |
| `host.permissions.set` | session_id, permissions (complete replacement) |
| `host.discovery.set` | enabled |
| `lan.discover` | optional seconds (up to 60) |
| `wake` | device_id, optional mac and destination |
| `guest.create` | device_id, token, scopes, ttl_seconds |
| `session.chat.send` | session_id, text (both directions) |

`connect` also accepts recording, view_only and connect_code. Exact permission
names include view, input, clipboard_read, clipboard_write, file_read, file_write,
audio, restart, privacy, chat, terminal and tunnel. Each operation checks current
authorization; only an incoming session accepts `host.permissions.set`.

Events include session.permissions, session.audio, session.error, session.feature_error and
session.waiting_restart. Reboot reconnect creates a new session handle and repeats
host authentication/approval. Native device requirements and recording format are
described in the SDK and assistance crate documentation. No media devices open
for rejected feature operations.

The default build enables all SDK capabilities. With `--no-default-features`,
select `audio` for native audio, `assist` for power/privacy/LAN/Wake-on-LAN/guest
links, and `recording` for local original-video storage. These forward to the
SDK and session features; omitted capabilities return `unsupported` without
opening native resources. Permission updates and view-only controls remain
available.

The `agent` feature forwards the SDK's structured automation capability. It is
enabled by default; host automation still requires explicit local opt-in. Agent
clients use the Rust SDK or the CLI's MCP entry point.
