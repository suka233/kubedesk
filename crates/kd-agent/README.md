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

## Linux system service

The Debian package starts `kubedesk-agent.service` at boot. The service owns the
device identity, registration, and connection policy. It follows the foreground
login on `seat0` through logind and runs a desktop helper with the login's
user ID, primary group, supplementary groups, and display environment. Capture,
input, and encoding run in the helper through the platform's native factories
over a private inherited socket.

X11 helpers can serve user sessions, display manager sign-in screens, and lock
screens. An X11 display manager that keeps its Xorg cookie root-only can use a
root helper for its sign-in screen. Unlocked Wayland sessions prefer the desktop
portal. Switching the foreground desktop or replacing a failed helper ends
sessions using that desktop. Controllers can reconnect to the same device once
the new helper is available.

The panel socket is `/run/kubedesk/panel.sock`. Kernel peer credentials identify
root and the active login. Root and members of `sudo`, `admin`, or `wheel`
can change service settings. Other active users can read state, answer incoming
requests, and disconnect sessions. The service grants screen view and keyboard
and mouse control. Files, terminals, and agent execution are outside its
permission policy.

The desktop panel handles interactive approvals when attached. In an unlocked
login without a panel, the service launches a GTK approval window as the login
user. The sign-in screen and locked sessions accept a verified fixed password
when the approval mode and server policy permit direct access. First-contact
protection can require a local confirmation.

Root owns `/var/lib/kubedesk` with mode 0700. Set optional service overrides in
`/var/lib/kubedesk/agent.toml` and restart the unit to apply them. For example:

```toml
server = "https://example.com"
unattended = "fixedPasswordDirect"
drm_capture = false
```

`unattended` also accepts `alwaysConfirm`, `passwordDirect`, and the legacy
boolean values. With the setting omitted, administrators can change the mode
from the panel. Set the fixed password from an administrator's panel. Use
`systemctl status kubedesk-agent` to check the unit and
`journalctl -u kubedesk-agent` to inspect its logs.

### Experimental DRM capture

Enable `drm_capture` in the administrator's panel or set it to `true` in
`agent.toml` and restart the unit. The setting defaults to `false`. With the
setting enabled, an active DRM output can be shared on a Wayland sign-in screen,
on a Wayland lock screen, or while the seat is at a terminal or has no login.
The same root helper can serve an approved connection on an unlocked Wayland
desktop if its portal rejects initialization or fails to answer within 20
seconds. The service tries the portal again after the fallback connections end.
The usual fixed-password and approval policy applies to all of these paths.

Only the dedicated root helper opens DRM devices and `/dev/uinput`. The desktop
app and ordinary login helpers use their X11 or portal backends. The DRM path
requires an active primary plane and a kernel with uinput. It uses the physical
CRTC layout to map the absolute pointer. Character and text injection assume a
US keyboard layout. The available EGL driver determines which tiled layouts can
be captured. Proprietary NVIDIA drivers and displays without an active scanout
are outside the supported configuration.
