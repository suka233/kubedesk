# Desktop assistance backends

Audio uses 48 kHz stereo, 20 ms Opus packets. Capture and playback queues are
bounded. Windows capture opens the default WASAPI output device in loopback
mode. macOS capture requires macOS 13 or later and Screen Recording permission;
it uses ScreenCaptureKit audio and excludes the process's own playback. Linux
captures the default PipeWire output monitor. When the native monitor cannot
open, a PulseAudio server or PipeWire's PulseAudio service can provide the
default monitor through `parec` from `pulseaudio-utils`. The system service
captures audio in the signed-in user's desktop helper.

The Rust `opus` wrapper links static libopus. On macOS install Homebrew `opus`
and `pkg-config`. Cross builds can select a native library directory with
`KD_OPUS_LIB_DIR`; Windows builds can use the same static library directory as
the other native media libraries. The upstream binding also builds a fallback
static archive. The selected native library must export the libopus API.

Windows privacy mode requires build 19041 or later and desktop composition.
It places a black, topmost, mouse-transparent window over the virtual desktop
and sets `WDA_EXCLUDEFROMCAPTURE`. An optional `BlockInput` guard generally needs
administrator/service privileges. Input injection is routed through its owning
thread. Dropping the guard unblocks local input. Ctrl+Alt+Del is an OS escape
from input blocking. This does not provide protection against another privileged
application, a physical camera or a different desktop.

macOS locking uses `pmset displaysleepnow`: enable immediate password-on-wake
in system settings for this to require authentication. Logout uses System Events
and may require Automation permission. Restart uses `shutdown` and needs
administrator privileges. Linux uses loginctl/systemctl and their local access
policy. A successful native call accepts the request; an application or the OS
can still cancel shutdown. Reconnecting after restart requires a startup service
with persistent device identity and a reachable listener.

mDNS publishes only device ID, display name and public-key fingerprint under
`_kubedesk._udp.local.`. These are untrusted hints. Authentication and TOFU still
take place on the direct encrypted connection. Discovery is opt-in and its handle
withdraws advertisements on drop. Hardware addresses travel only inside the
authenticated session. Wake-on-LAN sends a local UDP magic packet; firmware,
network adapter settings and local broadcast routing determine whether it wakes.

Local native checks:

```sh
cargo run -p kd-assist --example native_audio -- --version-only
cargo run -p kd-assist --example native_audio
cargo test -p kd-assist native_multicast -- --ignored --nocapture
```
