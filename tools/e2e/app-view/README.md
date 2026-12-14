# Remote application end-to-end tests

The scenarios drive a native AppKit fixture through a direct KubeDesk session on one Mac.
`single-window` captures an application display. `seamless` captures individual application
windows and checks input, a custom title bar drag, and popup timing.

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

## Run the scenarios

From the repository root, set `CARGO_TARGET_DIR`, `KD_DEVSIGN_CERT`, `KD_DEVSIGN_KEY`
and `PRODUCTION_HOST_LOG` to the paths described above. Keep the bundles in a
scratch directory. Specify `--production-log` again for each additional host log.

```sh
export KD_BRAND_FILE="${KD_BRAND_FILE:-$PWD/config/brand.official.toml}"
export KD_VPX_STATIC=1 KD_DAV1D_STATIC=1
cargo build --locked --release -p kd-cli --bin kubedesk

work="$(mktemp -d "$HOME/Library/Caches/kubedesk-e2e.XXXXXX")"
tools/e2e/app-view/make-host.sh "$work/TestHost.app" \
  "$KD_DEVSIGN_CERT" "$KD_DEVSIGN_KEY" "$CARGO_TARGET_DIR/release/kubedesk" "$KD_BRAND_FILE"
tools/e2e/app-view/make-test-windows.sh "$work/TestWindows.app" "$KD_BRAND_FILE"

tools/e2e/app-view/run.sh single-window \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --output "$work/single-window" --production-log "$PRODUCTION_HOST_LOG"

KD_E2E_HOST_LOG=info,kd_capture::macos::shareable_content=debug \
  tools/e2e/app-view/run.sh seamless \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --output "$work/seamless" --production-log "$PRODUCTION_HOST_LOG"
tools/e2e/app-view/make-test-windows.sh "$work/TestWindowsSecond.app" "$KD_BRAND_FILE" --second
tools/e2e/app-view/run.sh multi-app \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --second-test-app "$work/TestWindowsSecond.app" \
  --output "$work/multi-app" --production-log "$PRODUCTION_HOST_LOG"
```

The multi-app check opens both fixtures in one controller connection, sends
different text to their editors, and closes the first view. It checks that the
second window retains its stream and still accepts text. Exact editor receipts
are recorded separately in `events.jsonl` and `events-second.jsonl`.

### Open selected windows

The fixture starts with three windows. The controller opens one by ID, verifies
that the other two keep their physical frames, then creates a window and adds
an existing one. It checks the decoded streams, restoration of the original
frames, and that the new window stays open on a physical display after the view
ends. A second view starts with New Window and checks that it leaves the
existing windows in place. The controller verifies that the desktop stream still
delivers frames and records the selected IDs in `result.json`.

```sh
cargo build --locked --release -p kd-core --example app_view_startup
tools/e2e/app-view/run.sh window-choice \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --controller "$CARGO_TARGET_DIR/release/examples/app_view_startup" \
  --output "$work/window-choice" --production-log "$PRODUCTION_HOST_LOG"
```

### Share one stage across six windows

The fixture opens six differently colored windows. The controller checks each
crop on the same HEVC stream, switches focus, resizes one window, and opens a
menu with a distinct pixel marker. The pixel probes save coverage percentages.
The scenario requires all six initial crops to show content within 3000 ms
of the open request. It also records video rates with zero, one, and six
animated windows and live decoder counts before and after unsubscribing the
final window.

```sh
cargo build --locked --release -p kd-core --example app_view_startup
tools/e2e/app-view/run.sh shared-stage \
  --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
  --controller "$CARGO_TARGET_DIR/release/examples/app_view_startup" \
  --output "$work/shared-stage" --production-log "$PRODUCTION_HOST_LOG"
```

### Chromium startup and idle isolation

Set `CHROME_FOR_TESTING_APP` to the Chrome for Testing bundle. The runner opens a
local color fixture in a disposable profile. For matching, the controller
chooses a physical source display with no other application's visible
top-level windows. Keep a source display available for the test.

```sh
cargo build --locked --release -p kd-core --example app_view_startup
controller="$CARGO_TARGET_DIR/release/examples/app_view_startup"

tools/e2e/app-view/run.sh matched-startup \
  --host-app "$work/TestHost.app" --chrome-app "$CHROME_FOR_TESTING_APP" \
  --controller "$controller" --runs 20 \
  --output "$work/matched-startup" --production-log "$PRODUCTION_HOST_LOG"

tools/e2e/app-view/run.sh idle-isolation \
  --host-app "$work/TestHost.app" --chrome-app "$CHROME_FOR_TESTING_APP" \
  --test-app "$work/TestWindows.app" --controller "$controller" \
  --output "$work/idle-isolation" --production-log "$PRODUCTION_HOST_LOG"
```

`matched-startup` opens and closes Chromium on the same connection with
matching active. It records the elapsed time from each open request to the
first decoded frame that shows the fixture color. The fixture must appear
within five seconds of the first decoded frame. `result.json` contains every
sample and the nearest-rank P50 and P95. The limits are 1500 ms and 3000 ms,
respectively.

`idle-isolation` leaves Chromium and the editor open for a continuous
400 seconds without a decoded Chromium frame. It then requests Chromium quit
and resizes the surviving editor to verify that it still delivers a new frame.
The runner allows a second quiet interval if a local repaint interrupts the first.
Both scenarios record numbers and keep no frame images.

`seamless` accepts `--record-popup-latency` to record menu latency overruns without
failing the scenario. The menu still has to be discovered and decoded.

The first Rust build may take several minutes. Set `KD_E2E_HOST_LOG` to a Rust
log filter for the test host. It defaults to `info`. Include INFO output for
host startup and popup timings when adding more detailed filters.

The background host listens on an ephemeral loopback UDP port. Its device
key and settings live under the run's `host/data/` directory, which links to
`~/Library/Caches/kubedesk-e2e/host-data`. That directory is emptied at the
start of every run. Reusing one path keeps the host's virtual display
identities stable, so repeated runs do not add new displays to the system
settings. Run one host at a time. The generated
password is in `host/data/password` with mode `0600`. The controller has its
own data directory, and both sides run with discovery-server access disabled.
The background bundle has no Dock icon or URL handler.

TestWindows opens on the Mac and the host moves it to a virtual display.
The single-window and seamless checks click the editor and send two text segments. The system
pointer and focus can move, so leave the mouse and keyboard idle until the
runner exits. On completion, interruption, or failure the runner closes its
controller, lets its host restore the test window and remove the display,
and then stops TestWindows.

Both scenarios require the main frame to show the turquoise editor and record
an `editor_click` before the two text commits. The commits and the editor's
final value must agree on `Hello 中文`.

- `single-window` uses an 800 × 600 display. A top black band and dark corners
  are recorded in `expected_failures` and do not affect the exit status.
- `seamless` requires a window inventory with streams for the main window and
  the second window. Every window stream must produce a PNG without a top black
  band. The scan checks for four consecutive rows where at least 90% of the
  sampled central pixels are near black, within the first 48 rows or the top
  eighth of the image, whichever is smaller. The controller handles raw window
  corners.
- The seamless scenario opens the second window using the fixture button and
  drags its custom title bar. It checks the controller's ordered drag phases and
  the fixture's report that the window returned to its original position.
  It also checks discovery and decoding of the main window's menu.

| Output | Contents |
| --- | --- |
| `result.json` | Pass/fail, input assertions, frame checks, and expected failures in single-window mode. The seamless result also includes drag and popup timing data. |
| `controller.log` | Direct connection and app-view diagnostics |
| `frame.png` | Decoded application display frame from the single-window scenario |
| `windows/window-*-stream-*.png` | Decoded window stream frames from the seamless scenario |
| `events.jsonl` | TestWindows input, window geometry and control events |
| `host/` | Host logs, PID, local identity and test password |
| `test-windows/` | Fixture process logs and PID |

Keep the run directory private. Copy the specific logs, results or PNGs
needed for analysis without the `host/data/` or `controller-data/` directories.

## Measure window video

```sh
for policy in baseline optimized; do
  tools/e2e/app-view/run.sh latency --latency-policy "$policy" \
    --host-app "$work/TestHost.app" --test-app "$work/TestWindows.app" \
    --output "$work/latency-$policy" --production-log "$PRODUCTION_HOST_LOG"
done
```

Each policy runs twelve seconds per case on a fresh session. The still window
changes once every two seconds. The cadence window updates its timecode on each
display-link tick. The scroll window continuously moves fine text, and the drag
window moves rapidly between pauses. The JSON reports window FPS,
encoded payload bitrate, and p50, p95, and p99 for the first decoded instance of
each changed timecode. The raw and decoded reference files use the same video
timestamp and checked timecode. Text-region luma PSNR and the fixture's draw rate
are in each case's result.

The seamless scenario requires menu discovery less than 50 ms after host input
injection and decoding of the first frame containing the menu marker less than
100 ms after the controller sends the click.

Read `checks.popup` in `result.json` for the segment durations and boot-relative
microsecond timestamps. The runner enables menu timing on both ends. It joins
window events by window ID and injected input time, and video events by stream ID
and presentation timestamp. Capture and discovery run concurrently, so a sample
can precede the window inventory update. The timestamps share a clock on the
loopback Mac used by this scenario.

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
