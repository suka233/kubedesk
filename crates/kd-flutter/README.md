# Flutter bindings

This library adapts the SDK to Flutter through flutter_rust_bridge 2.13.0. It
builds as a dynamic library, static library, and Rust library. The only product
crate dependency is `kd-sdk`; its public APIs supply Ed25519 fingerprint
validation, physical HID lookup and authenticated session events.

Run `FRB_CODEGEN=flutter_rust_bridge_codegen just frb` with the matching v2
code generator and Flutter 3.44.x on PATH. This does not replace other installed
code generators. Generated Dart code lives in the bridge package's native
implementation; Rust glue lives in `src/frb_generated.rs`.

The texture plugin initializes and polls a Tokio LocalSet on the engine's
platform thread. Native host capture/input objects stay on that thread. Decoded
I420 frames enter a one-frame conversion queue, are converted to BGRA on a Rust
worker, and are synchronously copied into a native texture buffer. Session close
joins the conversion worker before unregistering the texture. Dart receives
identity, state, feature data, cursor bitmaps, display and statistics metadata.
Decoded screen pixels only use the texture ABI.

The callback ABI is declared in `flutter_packages/kd_texture/native/kd_texture.h`.
One engine owns the callback registry. All windows must be views of that engine;
additional independent engines are not supported by this process-wide client.

Native presentation logs include the submitted frame count, submission rate,
SDK decode rate, RTT, decode time, conversion time and submission time. These are
local pipeline and network measurements, not synchronized capture-to-display
latency measurements.


File queues are cached per session. Metadata requests run independently of the
input actor so slow directory listings cannot block key release or texture
presentation. Queue watches emit replacement snapshots. Session teardown stops
watchers, file queues, PTYs and loopback forwards.

Android builds use `cargo ndk -t arm64-v8a -t x86_64 -p 26 build -p kd-flutter`.
iOS builds use `cargo build -p kd-flutter --target aarch64-apple-ios` or
`aarch64-apple-ios-sim`. The mobile app's Gradle/Xcode phases bundle the native
library. Mobile builds omit libvpx and dav1d and use system H.264 decoding.
