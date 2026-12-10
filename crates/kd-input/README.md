# Desktop input

`kd-input` provides USB HID key mappings and synchronous Linux, macOS, and Windows input
injection. It does not depend on screen capture. Disable default features for
the dependency-free mapping tables, including WebAssembly builds.

```toml
kd-input = { path = "../kd-input", default-features = false }
```

## Key mappings

`HidUsage` stores `(page << 16) | usage`, matching Flutter physical-key IDs.
`mapping::CODE_TABLE` contains all 172 code values in the W3C UI Events code
recommendation, F13–F24, and additional media controls. Code strings are case
sensitive. Keyboard, consumer, generic-desktop, and telephony pages are kept
distinct; an unassigned standard code such as `FnLock` has no HID value.

```rust
use kd_input::{HidUsage, mapping};

assert_eq!(mapping::code_to_hid("KeyA"), Some(HidUsage::keyboard(4)));
assert_eq!(mapping::hid_to_macos(HidUsage::keyboard(4)), Some(0));
```

The functions `hid_to_code`, `hid_to_macos`, `hid_to_windows_scan`,
`hid_to_windows_vk`, and `hid_to_evdev` return `None` when no equivalent exists.
The reverse functions return a canonical usage. The `hids_from_*` iterators
return all candidates for ambiguous native codes. Windows virtual keys describe
a US keyboard; OEM virtual keys depend on the active keyboard layout. Physical
injection uses scan codes instead of that virtual-key table.

Canonical volume usages are consumer-page usages. Keyboard-page volume usages
are also accepted. `Hiragana` and `Katakana` are aliases of `Lang4` and `Lang3`.
Windows Enter/NumpadEnter share a virtual key but retain different scan prefixes.
Windows F24/Lang5 share scan code 0x76, and macOS Insert/Help share key code 0x72;
their reverse lookups preserve both candidates with the former as canonical.
macOS has no `kVK` equivalents for F21–F24 or several international PC keys;
attempting to inject an unavailable key returns `UnsupportedKey`.

## Native input

Enable the default `native` feature and construct `NativeInjector` or use
`create_injector(Vec<DisplayGeometry>)`. The constructor takes a complete display
snapshot. Recreate the injector when the display arrangement changes.

| API | Behavior |
| --- | --- |
| `mouse_move(display, x, y)` | Display-local physical pixels; top-left origin |
| `mouse_button(button, down)` | Left, right, middle, back, forward |
| `mouse_wheel(dx, dy, unit)` | Positive X right, positive Y up; fractional accumulation |
| `key(hid, down)` | Physical position, interpreted using the receiver's layout |
| `key_char(ch, down)` | Unicode scalar, with UTF-16 surrogate pairs supported |
| `text(text)` | Balanced Unicode character events for committed text |
| `release_all()` | Release in reverse press order, continuing past errors |

`DisplayGeometry` width and height are physical pixels. On macOS, `origin_x` and
`origin_y` are global Quartz points, and `scale_factor` converts display-local
pixels to points. Scale only the local coordinates; do not divide a negative
global origin by the scale. On Windows, origins and extents are physical desktop
pixels, independent of DPI scaling. `display_geometries()` reads a current
snapshot with the primary display first; applications can instead adapt capture
metadata to these units.

macOS uses Quartz events, including Unicode keyboard events and dragged-mouse
events. Common media controls use system-defined auxiliary events. Input
requires Accessibility permission. `permission_status()` checks without a
prompt; `request_permission()` requests access asynchronously. Construction and
each subsequent injection check access. Pixel and line scrolling are native;
the scroll implementation requires macOS 10.13 or later.

Windows uses `SendInput`, with E0 scan prefixes and a special `VK_PAUSE` path for
the E1 Pause sequence. Unicode injection sends each UTF-16 code unit. Mouse
coordinates normalize the supplied complete virtual desktop to 0–65535. Line
scrolling uses 120 wheel units per line; pixel scrolling is an approximation of
40 pixels per line because `SendInput` has no pixel-scroll API. The system's
wheel settings and target application determine the actual visible distance.

Windows injection calls `switch_to_input_desktop()` first. The returned
`InputDesktopGuard` restores the worker thread's prior desktop and closes the
opened handle. Use an input worker without windows or hooks. This stays in the
current session and window station; elevated applications or restricted input
desktops can reject injection. No Windows 10-specific APIs are used.

On X11, `create_injector()` uses XTest. On Wayland, the host's native resource
factory uses `PortalInjector` with the same RemoteDesktop session as capture.
The system dialog controls access to the keyboard, pointer, and monitors.
Some portals remember the grant across sessions. A ScreenCast-only portal
can share the screen. Absolute pointer events use the selected stream's
logical coordinates. The compositor's keysym support determines which
committed characters it can inject.

Keep calls ordered within one session and call `release_all()` on disconnect.
Repeated downs are tracked once. Failed batches may have posted a prefix, so
their held inputs remain tracked; cleanup attempts all releases, retains failed
ones, and supports retry. Drop also attempts cleanup. Permission revocation,
process termination, or OS restrictions can prevent cleanup. `text` rejects a
string containing a character already held through `key_char` before posting
any of that string. Applications that bypass normal text events can ignore
Unicode injection; physical mode remains available for shortcuts and games.

## Demo and validation

```sh
cargo run -p kd-input --example input_demo
cargo test -p kd-input
cargo test -p kd-input --test native_smoke -- --ignored
cargo build -p kd-input --target wasm32-unknown-unknown --no-default-features
cargo xwin build -p kd-input --target x86_64-pc-windows-msvc --examples
```

The demo waits three seconds, draws a small cursor square on the primary
display, clicks, types Unicode into the focused application, sends Shift+Tab,
and releases held input. Focus a text editor during the delay. The ignored
smoke test also posts real desktop input; ordinary unit tests do not.
