# Desktop service agent

The Windows service uses its desktop helper for capture, input, windows and
accessibility. Agent access is disabled until administrator-managed `agent.toml`
opts in, and remains bounded by server permissions and token device restrictions.

```toml
# Optional, explicitly restricted file root. Absent means no service file access.
# file_root = "C:\\Shared"
# Route discovery, rendezvous, and relay connections through a TCP proxy.
# proxy = "socks5://user:pass@example.com:1080"
# proxy = "http://example.com:3128"

[agent]
enabled = false
controls_while_paused = true
retain_output = false
allow_no_user = false
```

Agent exec defaults to the active console login user's primary token, obtained
with WTSQueryUserToken and used with CreateProcessAsUser by a dedicated helper
inside that login session. The service and helper use a local pipe with peer PID
checks; no stdio handles are inherited across sessions. No login user is a
refusal. An elevated login token must be requested as `administrator` and confirmed
locally. `system` always requires local confirmation; allowing no-login SYSTEM
execution additionally requires local policy. When no user UI can be created,
confirmation is refused. Inherited stdio handles are explicitly listed and a
kill-on-close job bounds service command descendants and deadlines.
Foreground mode inherits the caller's token; an elevated foreground process
always requires local command confirmation, even with an empty confirmation list.

The persistent status bar identifies agent activity and paused sessions. Its
Disconnect button stops current sessions. `agent.resume` presents a distinct
local confirmation. The desktop Agent methods refuse exec; only the service's
explicit execution request reaches the dedicated command helper after
authorization and consent. A replaced desktop helper invalidates retained
agent controls; reconnect before continuing.

Service file access, when explicitly configured, uses the restricted root under
service authority. It does not impersonate the login user for filesystem calls.
Service interactive terminals remain disabled because their user-token PTY adapter
is not implemented. Normal user-process hosts support agent terminal sessions.
