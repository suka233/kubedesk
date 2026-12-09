# Remote application end-to-end tests

The `single-window` scenario drives a native AppKit test window through a direct KubeDesk
session on one Mac. It saves a PNG from the controller's decoded video and JSON Lines from
the test window.


> **Output and data directories must be outside `~/Documents`, `~/Desktop` and
> `~/Downloads`.** The test host is started through LaunchServices as its own
> responsible process, and macOS privacy protection stops it from opening files in
> those folders, which makes `open` fail with error -10810. Use a directory such as
> `~/Library/Caches/kubedesk-e2e/<run>`.

## Prerequisites

- macOS 13 or later with an unlocked graphical login, Xcode command-line tools, the
  repository's Rust toolchain, Python 3.11 or later, OpenSSL and `rcodesign`.
- Static libvpx and dav1d archives and headers for the release CLI. Set
  `KD_VPX_LIB_DIR` and `KD_VPX_INCLUDE_DIR`, or `KD_DAV1D_LIB_DIR` and
  `KD_DAV1D_INCLUDE_DIR`, when `pkg-config` does not locate the respective
  static archive. Use a dedicated `CARGO_TARGET_DIR`.
- The brand TOML and stable development PEM certificate and key that match the
  installed app's signing identity. macOS must already grant that identity
  Accessibility and Screen Recording. Compare the designated requirements with
  `codesign -dr - PATH_TO_APP` for each bundle. Grants made to a different
  bundle identifier, such as a separately signed login item, may be unavailable.
- A readable INFO log covering the current production host from startup. Supply
  the log of each process that can host remote sessions. For example, use the
  desktop's `logs/kubedesk.log` when the desktop is the host. A desktop log
  alone cannot attest to sessions handled by a separate login item.

The runner reads each log and its `.1` rotation when present. It tracks
approved or started sessions until the corresponding end, and stops when
it sees an active session or cannot establish that the log covers startup.
It checks again during setup and while the controller is running. Use it
during an idle period because log delivery and polling leave a short interval
in which a new production session may begin.

## Run the single-window scenario

From the repository root, set `CARGO_TARGET_DIR`, `KD_DEVSIGN_CERT`, `KD_DEVSIGN_KEY`
and `PRODUCTION_HOST_LOG` to the paths described above. Keep the bundles in a
scratch directory. Specify `--production-log` again for each additional host log.

```sh
export KD_BRAND_FILE="${KD_BRAND_FILE:-$PWD/config/brand.official.toml}"
export KD_VPX_STATIC=1 KD_DAV1D_STATIC=1
cargo build --locked --release -p kd-cli --bin kubedesk

work="${CARGO_TARGET_DIR%/*}/app-view-e2e/$(date +%Y%m%d-%H%M%S)"
tools/e2e/app-view/make-host.sh "$work/TestHost.app" \
  "$KD_DEVSIGN_CERT" "$KD_DEVSIGN_KEY" "$CARGO_TARGET_DIR/release/kubedesk" "$KD_BRAND_FILE"
tools/e2e/app-view/make-test-windows.sh "$work/TestWindows.app" "$KD_BRAND_FILE"

tools/e2e/app-view/run.sh single-window \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --output "$work/single-window" --production-log "$PRODUCTION_HOST_LOG"
```

The first Rust build may take several minutes. Allow about 10–25 seconds for
the scenario with an already built CLI. Startup and controller timeouts can
extend a failing run.

The background host listens on an ephemeral loopback UDP port. Its device
key and settings live under the run's `host/data/` directory. The generated
password is in `host/data/password` with mode `0600`. The controller has its
own data directory, and both sides run with discovery-server access disabled.
The background bundle has no Dock icon or URL handler.

TestWindows opens on the Mac and the host moves it to an 800 × 600 virtual
display. The test clicks the editor and sends two text segments. The system
pointer and focus can move, so leave the mouse and keyboard idle until the
runner exits. On completion, interruption, or failure the runner closes its
controller, lets its host restore the test window and remove the display,
and then stops TestWindows.

The scenario passes when all of these checks pass.

- An `editor_click` event precedes the committed English and Chinese text.
  Both the log and the editor's final value must agree on `Hello 中文`.
- The decoded frame contains the turquoise editor. Within the first 48
  rows, it has no run of four or more rows where 90% of the sampled
  central pixels are near black.
- Each of the four corner samples has fewer than five near-black pixels
  with alpha of 128 or higher in its 36-pixel triangle. The current single-window capture can
  show a black strip and dark corners. These are reported as failures and
  return exit status 1.

| Output | Contents |
| --- | --- |
| `result.json` | Pass/fail, input assertions, band length and counts for each corner |
| `controller.log` | Direct connection and app-view diagnostics |
| `frame.png` | Controller's decoded app-view frame immediately before input |
| `events.jsonl` | TestWindows input, window geometry and control events |
| `host/` | Host logs, PID, local identity and test password |
| `test-windows/` | Fixture process logs and PID |

Keep the run directory private. Copy the specific logs, results or PNGs
needed for analysis without the `host/data/` or `controller-data/` directories.

## Run the host separately

`host.sh status` reports the PID, listener and the two permissions from the
host's startup log. The same output directory identifies the process for
`stop`.

```sh
tools/e2e/app-view/host.sh start --app "$work/TestHost.app" \
  --output "$work/host-only" --production-log "$PRODUCTION_HOST_LOG"
tools/e2e/app-view/host.sh status --output "$work/host-only"
tools/e2e/app-view/host.sh stop --output "$work/host-only"
```

Use an unused output directory for each start. Close the test processes before
removing their scratch bundles.

## TestWindows controls

The main window has a system title bar, its own menu-bar menu, a pop-up button,
an editable text view and a moving timestamp strip. Right-click the main window
background for its contextual menu. The buttons open a sheet, a standalone
alert and a second window with a draggable custom title bar. The second
window opens on demand so that it cannot cover the editor during the smoke test.

The notification button uses existing notification authorization. With no grant,
it records `notification_unavailable` and leaves system settings alone. The Dock
button switches between a badge of 7 and a cleared badge. For frame timing, sample
the 48 black-or-white cells between the two green markers, leftmost bit first.
The value is Unix epoch milliseconds at draw time. Event timestamps use system
uptime in milliseconds.

## Windows VM UI test plan

1. On an idle Mac, start the same host using `host.sh start` and add
   `--listen "$MAC_TEST_INTERFACE_IP:46000"`, with an address on a test
   interface reachable from the Windows guest. Verify the actual listener
   with `host.sh status`. Direct transport needs UDP. Open the fixture by
   path using `open -n "$work/TestWindows.app" --args --events "$work/vm-events.jsonl"`.
   Keep its `ready` PID so the test harness can close that instance after
   disconnecting and stopping the host.
2. In the logged-in guest, build the native Windows desktop in debug mode
   with `config/brand.example.toml` and use a fresh `KD_DATA_DIR`. As a
   manual connectivity check, enter the Mac's numeric `IP:port` in the
   connection field and use the generated test password. For automation,
   read the Mac's `host-only/data/password` through a guest read-only share
   scoped to that file and pass it in memory to `ConnectRequest` with
   `peerId` set to the same endpoint and `rememberPassword: false`.
3. Extend the debug-only dispatcher in
   [the windowing driver](../../../apps/desktop/lib/windowing/e2e_driver.dart)
   with a remote-app mode. Open the authenticated session in the workspace,
   launch TestWindows from the app catalog and reuse its snapshot, coordinate
   conversion and `E2E HOLD` hooks. Implement the Windows side of
   `NativeWindowHost.debugMouse` in the debug runner by queuing mouse events
   for the target window. The current implementation of that hook is in the
   macOS runner.
4. At each `E2E HOLD` marker, use an interactive Windows helper to capture
   the guest desktop to a PNG. Use the virtual-screen rectangle with
   `System.Drawing.Graphics.CopyFromScreen`, and use the driver snapshot
   to locate windows in those pixels. Keep the PNGs with the driver log
   and the Mac fixture's events. [Microsoft's screen capture API](https://learn.microsoft.com/en-us/dotnet/api/system.drawing.graphics.copyfromscreen)

The loopback scenario keeps the host port off the network. With a test
interface listener, macOS Firewall can prompt when the guest first attempts
to connect to the new app. Whether it prompts or silently allows or denies
the flow depends on the Mac's app rules, signature trust and firewall policy.
A certificate that matches a privacy grant does not establish a firewall rule.
[Apple's firewall documentation](https://support.apple.com/en-me/guide/mac-help/mh34041/mac)
