# Remote probe

Runs a JSON input script against an authenticated remote device and saves decoded
frames as PNG files. The executable's only dependency is `kd-sdk`.

```sh
cargo run -p remote-probe -- --server http://example.com:8080 \
  --id device-one --password 'example password' --data-dir data/probe \
  --script examples/remote-probe/script.json --out output/probe
```

The data directory stores the identity and trusted keys. Use a separate directory
from a running host or viewer. A changed peer key is refused. First-use server
fingerprints and session SAS are printed to stderr for independent verification.

Scripts are arrays of objects, each containing one action:

```json
[
  {"wait_ms": 500},
  {"move": [100, 80]},
  {"click": "left"},
  {"click": "right"},
  {"double_click": "left"},
  {"wheel": [0, 2]},
  {"key": "KeyA", "down": true},
  {"key": "KeyA", "down": false},
  {"combo": ["ControlLeft", "KeyA"]},
  {"text": "Hello 你好"},
  {"wait_ms": 500},
  {"snapshot": "after"}
]
```

Moves use physical pixels relative to the primary display's top-left corner.
Wheel deltas are lines, positive right/down. Keys are validated using the SDK's
W3C-to-HID mapping. A combo presses its keys in order and releases new presses in
reverse order; previously held keys retain their state. Double clicks use an
80 ms interval. Snapshot names contain letters, numbers, underscores or hyphens;
portable reserved device names are rejected. Each snapshot writes `<out>/<name>.png`
and replaces an existing file with that name. PNG uses lossless uncompressed RGB.

Waits keep consuming decoded frames. A snapshot saves the newest available frame,
waiting up to ten seconds for the first frame. Input transmission does not
acknowledge the remote application's redraw; add a wait before a snapshot when
that redraw matters. The script is validated before connecting. Script or output
errors still trigger reverse-order input release and encrypted Close/echo.

Paths, SAS and per-step timings go to stderr. After an authenticated session ends,
stdout contains one JSON summary, including success, received frame count, average
FPS, duration, RTT, codec and connection path. Average FPS counts frames delivered
to the probe over script execution, including waits and snapshot writes. Intermediate
frames can be overwritten by the SDK. Its decoded count and RTT update every 500 ms;
short runs may report zero before the first measurement. The SDK does not expose
the negotiated codec, so `codec` is `null` with `codec_status: "unavailable-in-sdk"`.
No codec is inferred from preference order. Failed connections and invalid scripts
exit nonzero; established sessions also emit `success: false` on execution or
cleanup failure.

Before closing, the probe releases all keys/buttons it may have pressed. The host
also performs its native `release_all` when the authenticated session ends. Process
termination or a broken connection can prevent transmission of cleanup events.
