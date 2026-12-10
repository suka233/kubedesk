# KubeDesk desktop

Flutter desktop application for Linux, macOS, and Windows. It is the controller and
host user interface: home page, first-run setup, connection flow, remote
session windows with tabs, file transfer, chat and settings.

The interface talks to the core only through the abstract API in
`flutter_packages/kd_bridge`. Today the app starts with the mock
implementation of that API (`package:kd_bridge/mock.dart`), so every screen
can be used without a server.

## Layout

| Path | Contents |
| --- | --- |
| `lib/main.dart` | Start-up: mock client, settings, window workspace, host coordinator |
| `lib/brand.dart` | Product name, application identifier, version (overridable with `--dart-define`) |
| `lib/shell/` | `KdApp` (theme, language) and the settings controller |
| `lib/windowing/` | Windows and tabs: workspace model, tab strips, drag and drop between windows, native window channel |
| `lib/features/home/` | Home page: device ID, one-time password, connect box, recent connections |
| `lib/features/onboarding/` | First-run server setup, fingerprint check, macOS permission guide |
| `lib/features/connect/` | Connection progress and error dialogs |
| `lib/features/session/` | Remote picture, input mapping, IME, toolbar, status |
| `lib/features/files/` | Two-pane file manager, transfer queue, conflict dialog |
| `lib/features/chat/` | Session chat panel |
| `lib/features/host/` | Incoming-request window and the "being controlled" bar |
| `lib/features/settings/` | Settings page and fixed-password dialog |
| `lib/features/debug/` | Debug menu, only shown with the mock client |
| `lib/l10n/` | Messages (`src/*.json`), generated ARB files and localisation code |
| `linux/`, `macos/`, `windows/` | Platform projects, including the native window manager |

## Run

```sh
cd apps/desktop
flutter run -d macos        # or: flutter run -d windows
```

Build and package for Linux with Docker from the repository root. See the
[Linux desktop build instructions](../../tools/linux-desktop/README.md).

Checks for the whole Flutter workspace run from the repository root with
`just flutter` (analysis, localisation check and all tests).

## Brand configuration

The development app uses `KubeDesk Dev` and `com.usekube.kubedesk.dev`. The defaults
in `lib/brand.dart` and `macos/Runner/Configs/AppInfo.xcconfig` match the Rust
configuration in `config/brand.example.toml`. The native client supplies the
embedded Rust identity to the interface. Dart build-time values can also be
set with `--dart-define` for `KD_PRODUCT_NAME`, `KD_APPLICATION_ID` and
`KD_VERSION`. The Windows executable name comes from `windows/brand.cmake`.

## Localisation

Messages live in `lib/l10n/src/<area>.json`, one entry per key with an `en`
and a `zh` text (and optional `desc` and `placeholders`). After editing run
`just l10n` from the repository root; it merges the files into
`lib/l10n/app_en.arb` / `app_zh.arb` and regenerates the Dart code.
`dart run tool/merge_l10n.dart --check` fails when the ARB files are stale.

## Windows and tabs

Every window is a separate native window showing one view of the same Flutter
engine, so a session (and its video texture) moves between windows without
being recreated. Tabs can be reordered, dragged out into a new window, or
dropped anywhere on another window to merge into it; the window under the
pointer is chosen by stacking order. The Dart side is in `lib/windowing/`, the
native side in `macos/Runner/WindowManager.swift` and
`windows/runner/window_manager.cpp`.

## Developer tools

- `tool/dev/with_lock.sh <command>` serialises builds started from several shells.
- `tool/dev/shot.sh <process-name> <dir>` saves a PNG of each on-screen window of a process (macOS).
- `tool/e2e/run_macos_e2e.sh "build/macos/Build/Products/Debug/KubeDesk Dev.app" <dir>` runs the scripted tab-drag scenarios against a debug build.
- Files named `dev_preview.dart` under `lib/features/` are debug-only entry points for looking at one feature in isolation (`flutter run -t <file>`); production code does not import them.

## Native builds

Use Flutter 3.44.x with Cargo, pkg-config, libvpx and dav1d available. The default
entrypoint loads the native SDK. `flutter run -d macos --dart-define=KD_MOCK=true`
or `KD_MOCK=1` selects the mock. A directly launched executable also accepts
`--mock`. `KD_DATA_DIR` overrides persistent application storage.

`flutter build macos` builds and embeds the Rust library and its non-system
codec dylibs. The macOS application runs without App Sandbox so desktop capture
and authorized remote input can use the platform APIs. Development signing:

```sh
KD_DEVSIGN_CERT=/path/to/cert.pem KD_DEVSIGN_KEY=/path/to/key.pem \
  tools/macos/sign-dev.sh "apps/desktop/build/macos/Build/Products/Release/KubeDesk Dev.app"
```

The bundle identifier is `com.usekube.kubedesk.dev`. The signing script uses a
certificate-bound designated requirement, preserving the identity checked by
TCC across rebuilds. Keep the same certificate and key outside the checkout.

Windows CMake builds kd-flutter for the Flutter target architecture and copies
kd_flutter.dll next to the executable. For a prebuilt library, set
`KD_FLUTTER_DLL` before `flutter build windows`. Building Rust also requires the
target's libvpx library and headers through KD_VPX_LIB_DIR/KD_VPX_INCLUDE_DIR.

For a local native smoke test, build `--debug -t tool/native_smoke.dart` and
launch with KD_SERVER, KD_SERVER_KEY, KD_DATA_DIR, KD_SMOKE_PEER and
KD_SMOKE_PASSWORD. This entrypoint checks native raster consumption, chat,
ordered input, explicit unsupported errors, texture sharing across views and
texture cleanup, and prints hold points for window screenshots. Use an isolated
local server and synthetic pattern host.
