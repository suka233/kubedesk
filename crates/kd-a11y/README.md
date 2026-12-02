# Desktop accessibility

This library lists native desktop windows, snapshots accessibility controls, and
observes local keyboard and pointer activity. It contains no network or session
policy. Control actions use accessibility providers and do not move the pointer.

```rust,no_run
use kd_a11y::{Accessibility, Action, NameMatch, Query, SnapshotOptions, WindowTarget};

let client = Accessibility::new()?;
let tree = client.snapshot(WindowTarget::Foreground, SnapshotOptions::default())?;
let query = Query {
    name: Some(NameMatch::Exact("Save".into())),
    role: Some("button".into()),
    ..Query::default()
};
if let Some(button) = tree.find(&query).next() {
    client.perform(button.id, Action::Invoke)?;
}
# Ok::<(), kd_a11y::Error>(())
```

`list_windows()` returns window IDs, titles, process information, pixel bounds,
foreground state, and optional minimization state. `permissions()` performs
non-interactive permission checks. `Accessibility::snapshot()` accepts a window
ID or the foreground window. `Snapshot::find()` combines exact/substring names,
roles, and automation IDs. Names and IDs are case sensitive. Common native roles
are normalized to names such as `button`, `text_field`, and `menu_item`.

`Accessibility::perform()` supports invoke, set value, focus, toggle, expand,
collapse, select, and scroll into view. Providers may reject an operation or omit
its pattern. Unsupported capabilities return an error. IDs belong to one client
and its most recent snapshot; refreshing the snapshot invalidates earlier IDs.
Native providers can also invalidate controls when the application changes.

Snapshots include the root at depth zero. Default limits are depth 12 and 2,000
nodes; the supported maxima are depth 128 and 100,000 nodes. `truncated` reports content
omitted by limits or inaccessible children. Linux text values are limited to
16,384 characters. Password values are omitted. A snapshot is an observation of
changing UI, so it cannot make subsequent actions transactional.

## Coordinates

Rectangles use physical pixels, top-left origins, and the same display transforms
as screen capture. Windows and X11 use global desktop pixels. macOS uses each
display's logical origin multiplied by its scale. `PixelBounds::display_id`
identifies the Core Graphics display; subtract that display's capture pixel
origin to get display-local coordinates. A rectangle crossing displays uses the
display with the largest logical overlap, extending that display's transform
over the rectangle. It must be interpreted against that capture display, rather
than as one uniform atlas across displays with different scales.

## Native services

- Windows uses `EnumWindows`, DWM frame bounds, and UI Automation. Its dedicated
  accessibility worker initializes COM as MTA. Per-thread Per-Monitor V2 DPI
  awareness preserves the host process's DPI policy. A cache request
  obtains the subtree and its properties in one operation. Snapshot limits bound
  the returned tree; UI Automation still fetches the provider's entire subtree.
  Provider connection/transaction timeouts are 2/5 seconds. Desktop and process
  integrity boundaries still apply. Cached references are released before COM.
- macOS uses Core Graphics and Accessibility. Accessibility access is required
  for trees and actions; Input Monitoring enables the listen-only event tap.
  Screen Recording controls protected window titles. No permission prompts are
  requested. Without Accessibility, offscreen windows have unknown minimization
  state and can include hidden windows. Foreground matching uses the frontmost
  application's first onscreen window. Root matching uses bounds and, when
  needed, titles; ambiguous matches return an error. Native messaging has a
  two-second timeout per call.
- Linux supports X11/EWMH, AT-SPI over D-Bus, and XInput2. It requires an EWMH
  window manager and an accessibility bus for the corresponding capabilities.
  Missing services return `Unavailable`. Native Wayland is unsupported. A
  complete AT-SPI operation has a 30-second deadline. Window roots are matched
  by owning process, screen bounds, and title; ambiguous matches return an error.

## Hardware input

`InputMonitor::start()` owns a background listener. `statistics().last_input` is
the most recent observed hardware timestamp, or `None` before one is known.
`recv_timeout()` and `try_recv()` read the bounded 256-event stream. Statistics
remain current even when the stream fills; dropped events and fatal listener
failures are reported. Key contents are not collected.

Windows filters the low-level injected flags. Linux rejects XTest devices and
unknown device sources, refreshing the device map after hierarchy changes.
macOS checks both source state and posting process ID. Without event-tap access,
it polls the HID system idle clock every 50 milliseconds and emits only inferred
`Activity` events. `InputMode::HardwareIdlePolling` exposes that reduced fidelity;
multiple hardware events between polls cannot be recovered. OS source metadata
and HID idle state are cooperative activity signals. Virtual HID drivers,
spoofed device identities, and software posting into hardware state cannot be
reliably distinguished from physical activity by these APIs.

## Demo and checks

```sh
cargo run -p kd-a11y --example a11y_demo -- windows
cargo run -p kd-a11y --example a11y_demo -- tree --depth 4
cargo run -p kd-a11y --example a11y_demo -- tree --window Editor --depth 8
cargo run -p kd-a11y --example a11y_demo -- find --name Save --role button
cargo run -p kd-a11y --example a11y_demo -- invoke --name Save
cargo run -p kd-a11y --example a11y_demo -- watch-input --seconds 10
cargo test -p kd-a11y
cargo clippy -p kd-a11y --all-targets -- -D warnings
just build-windows -p kd-a11y --examples
```

The demo's default target is the foreground window. Use `--window` if the terminal
is in front. Invoking requires one match in a complete snapshot. Permission
status and observation mode are printed separately from hardware events.

Native tests are ignored by default. In a local desktop session, run
`cargo test -p kd-a11y --test native -- --ignored --nocapture`. Linux container
tests use an isolated Xvfb display, Openbox, D-Bus, and a GTK fixture:

```sh
docker build -t kd-linux-test tools/linux-test
docker run --rm --init \
  --mount "type=bind,src=$PWD,dst=/workspace,readonly" \
  --mount type=volume,src=kd-linux-test-target,dst=/target \
  --mount type=volume,src=kd-linux-test-registry,dst=/usr/local/cargo/registry \
  --entrypoint sh kd-linux-test \
  /workspace/crates/kd-a11y/tests/run-linux.sh
```

The fixture checks window geometry, foreground/minimized states, control actions,
snapshot bounds, stale IDs, missing buses, and XTest filtering. Xvfb cannot
produce physical input. To validate positive hardware detection, run
`watch-input` in a local X11 desktop and physically type, move, and scroll; then
repeat with `xdotool` and confirm only the injected counter changes. Equivalent
physical-versus-injected checks are necessary on Windows and authorized macOS
desktops. The library does not enforce when an agent should pause or resume.
