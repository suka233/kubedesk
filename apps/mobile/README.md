# KubeDesk mobile

Flutter application for Android and iOS. It controls other devices (touch
control of the remote screen, special keys, files, chat, QR sign-in and QR
connect) and offers experimental Android screen sharing and remote input.

The interface talks to the core only through the abstract API in
`flutter_packages/kd_bridge`. The app starts with the native implementation;
mock mode works without a server. In mock mode peer IDs select a connection outcome (`offline`,
`notfound`, `pw-1` with password `demo123`, `keychanged`, `reject`, `timeout`,
`slow`, `ratelimit`, `network`, `srvkey`); any other ID connects.

## Layout

| Path | Contents |
| --- | --- |
| `lib/main.dart` | Start-up: native or mock client, settings, phone preferences |
| `lib/brand.dart` | Product name, application ID, and version used by the interface |
| `lib/shell/` | `KdApp` (theme, language), touch theme, settings, phone-only preferences, routes |
| `lib/features/home/` | First-run gate, home page, recent connections, this device |
| `lib/features/onboarding/` | Server setup with fingerprint check |
| `lib/features/connect/` | Connection progress, errors, password and changed-key sheets |
| `lib/features/session/` | Remote screen, touch engine, keyboard, special keys, toolbar, options |
| `lib/features/files/`, `lib/features/chat/` | File transfer and chat of a session |
| `lib/features/scan/` | Camera scanner, QR decoding, sign-in and connect confirmations |
| `lib/features/host/` | Experimental Android host entry (permission guide, connection code) |
| `lib/features/settings/` | Settings and about |
| `lib/l10n/` | Messages (`src/*.json`), generated ARB files and localisation code |
| `lib/dev_preview.dart` | Debug-only entry that opens one screen directly (see below) |

## Run

```sh
cd apps/mobile
flutter run -d <device>
```

Checks for the whole Flutter workspace run from the repository root with
`just flutter`.

## Touch control

Touchpad mode (the default): one finger moves a cursor relatively, like a
laptop touchpad, faster for quick strokes (the cursor speed is a setting). The
cursor is drawn by the phone, so it follows the finger at once; only its shape
and whether it is shown come from the other computer, and when somebody at that
computer moves the pointer, the cursor goes there once the phone has been left
alone for a second. A tap is a left click at the cursor, two quick taps a double
click. Touch and hold (0.35 seconds) buzzes and brings up a magnifier round the
cursor: lifting without sliding is a right click, sliding holds the left button
from that moment and lifting lets go. Two fingers move the picture anywhere (a
quarter of it stays on screen) and pinch zooms it; a tap with two fingers fits
it to the screen again. The cursor is kept where all of it can be seen: out of the
toolbar that lies over the bottom of the picture, and its whole shape (not only
its tip) on the screen. While it is within 40 pixels of that edge of the screen,
the picture walks on by itself, up to the other screen's edge (the picture can go
far enough to bring its bottom out from under the toolbar); a picture pulled
from under the cursor, or a toolbar or keyboard that takes room from it, leaves
it at the edge of the screen. The cursor is shown as soon as a finger has moved
it, also while the other computer says its pointer is hidden (it hides it while
somebody types). A bar along the right edge of the screen scrolls the window under the cursor: drag
it (sideways to scroll sideways, with a glide after a flick), tap an arrow for
about three lines, hold an arrow to keep scrolling, faster and faster.

Direct tap mode: the cursor goes where the finger is; a tap clicks, two quick
taps double click, a long press (half a second) is a right click, one finger
sliding moves the picture (it follows the finger from where it touched, within
the picture's edges; nothing is sent to the other computer, so nothing is
dragged there), two fingers tapping are a right click, two fingers sliding
scroll (a zoomed-in picture moves first, and scrolling takes over once it
reaches its edge) and pinching zooms. The scroll bar of the touchpad mode is
there too, and scrolls the window under the cursor (the last place that was
tapped; the middle of the screen when the picture was moved so that this is out
of sight). A tap, a double tap, a long press and a right click with two fingers
are shown as a ring at the finger and buzz briefly; the buzz follows the
haptics setting, and with animations switched off the ring is a dot that only
fades.

The scroll stick: a round button in the middle of the toolbar, in both modes, for
scrolling in every direction and for fine adjustment. Press and hold it, then
slide the finger up, down, left or right (or across, both ways at once): the
direction is that of the scroll and the distance from where the finger touched
is its speed, up to 44 pixels. Within 8 pixels nothing happens; just past that
it crawls at about two lines a second, so that it can be stopped on a single
line (a light tap on the finger marks each line, spaced out when it goes
fast), and the speed rises steeply towards the rim. A slide that is mostly along
one axis scrolls along it only. Lifting the finger stops it. The finger is the stick
(it moves where it touched); what it does is shown in an indicator that opens
above the toolbar while it is down, where the hand does not hide it and always
entirely on the screen: a knob that goes the way the finger goes, in proportion,
the arrow of the direction that scrolls, and an arc on the rim that widens with the
speed. Near the bottom of the screen, where there is less room to slide down, the
rim of that direction is nearer, and the knob reaches its rim there too. A tap
only says how it is used. It sends the
same phased pixel scrolling as the scroll bar, on both axes, and the two do not
scroll at the same time: whichever has a finger on it first has the wheel. The
logic lives in `lib/features/session/scroll_stick_controller.dart`.

Each mode's hint on how it works comes up once, the first time the mode is in
use, and is remembered (also across runs of the app; a hint that was shown and
not dismissed does not come back). The touch mode picker and the settings have
a gesture guide that lists every gesture of both modes whenever it is wanted.
Phones that saved the workspace or touchpad mode of earlier versions start in
the touchpad mode; a saved direct mode is kept. The first session after the
change shows a hint that says what is different. The gesture logic lives in
`lib/features/session/touch_engine.dart` and the scroll bar's in
`lib/features/session/scroll_bar_controller.dart`; neither has widget
dependencies.

## Clipboard

On the phone the app itself reads and writes the system clipboard (Android and iOS
give a background service no access to it). Sync switches itself on once a session
is up and the other computer allows the clipboard; **Clipboard sync** in the session
options turns it off and on again. A device the user switched it off for is
remembered (by its ID) and left off next time, until the user switches it on there
again. The switch shows what the session really does.

What the other computer copies, text or an image, is written to the phone's
clipboard and a note says so (Android 13 and later put up their own notice, so the
app stays quiet there). What is on the phone goes the other way only when the user
is at the phone: with the clipboard button of the toolbar, before a Ctrl or
Command + V shortcut is sent from the on-screen keys or a hardware keyboard, and,
on Android only, on returning to the app. An iPhone asks the user to allow every
read of the clipboard, so it is never read by itself. An item that was just
received, or just sent, is not sent again. Files are not synced; use file transfer.

## Brand configuration

Development builds use `KubeDesk Dev` and `com.usekube.kubedesk.dev`.
Android takes these defaults from `android/brand.properties` and passes the
same values to Dart. To build an Android APK for a distribution channel, set
`KD_BRAND_FILE` to its brand TOML. The `product_name` and `application_id`
entries set the Android label and application ID and the Dart identity.

```sh
cd apps/mobile
KD_BRAND_FILE=/path/to/channel.toml flutter build apk
```

To sign a release APK, export `KD_ANDROID_KEYSTORE` (path to a PKCS12 keystore),
`KD_ANDROID_KEY_ALIAS`, and `KD_ANDROID_KEYSTORE_PASSWORD` (the shared store and
key password), then run `flutter build apk --release`. Keep the keystore and
password outside the repository. With all three variables unset, release builds
use the debug key so `flutter run --release` works. If any variable is set, all
three must have nonempty values.

The iOS project uses the development identity from `ios/Flutter/Brand.xcconfig`.

## Localisation

Messages live in `lib/l10n/src/<area>.json`, one entry per key with `en` and
`zh` texts. After editing run `tool/l10n.sh` (or `just l10n` from the root);
`dart run tool/merge_l10n.dart --check` fails when the ARB files are stale.

## Looking at one screen

`lib/dev_preview.dart` opens a screen without clicking through the app:

```sh
flutter run -t lib/dev_preview.dart --dart-define=KD_SCENE=session \
  --dart-define=KD_THEME=dark --dart-define=KD_LANG=zh
```

Scenes: `onboarding`, `home`, `settings`, `host`, `scan`, `scan-login`,
`scan-connect`, `session`, `files`, `chat`, `connect-progress`,
`connect-password`, `connect-offline`, `connect-keychanged`. The options can
also be given at launch without rebuilding: as entry-point arguments (Android:
`--esal dart_entrypoint_args scene=session,theme=dark`) or as lines
`scene=session` in a file `kd_preview.txt` in the app's temporary directory
(iOS simulator: the `tmp` folder of `xcrun simctl get_app_container <device>
<bundle id> data`).

## Third-party packages

`camera` (camera preview and frames), `zxing2` (QR decoding), `qr` (QR
drawing), `shared_preferences` (phone-only preferences). All are BSD-3-Clause.


## Native core

The normal entry point uses the native SDK. Use `--dart-define=KD_MOCK=true` or
pass `--mock` as an entry-point argument for the in-memory implementation. The
preview entry point continues to use mock scenes.

Deployments can supply `KD_SERVER` and `KD_SERVER_KEY` as Dart defines; the latter
is the independently verified base64 Ed25519 server key. Otherwise configure and
trust a server in the app. Identity and downloaded files stay in app storage.

Android requires cargo-ndk, the arm64 and x86_64 Rust Android targets and NDK 28.2.
Gradle downloads the JVM certificate-verification component from its upstream
Maven archive, using the version selected in `Cargo.lock`.
iOS requires the device and arm64 simulator Rust targets. Gradle and Xcode build
and embed the Rust core. Both platforms currently use system H.264 video decoding
and native textures. iOS supports controller mode. Android also offers experimental
hosting: open **Share this phone**, enable the accessibility service, authorize
screen capture, then tap **Start sharing**. A foreground notification stays visible
while capture runs. Stop from that notification or the sharing page.

Android hosting uses MediaProjection and the system MediaCodec H.264 encoder;
an emulator may use a system software codec. It supports one viewer, taps, swipes
and text in an accessibility-editable focused field. Rotation ends sharing and
requires fresh consent. Protected screens and apps that do not expose editable
accessibility nodes may prevent capture or text input.

`tool/native_smoke.dart` accepts the deployment defines plus `KD_SMOKE_PEER` and
`KD_SMOKE_PASSWORD` for local integration verification. It opens a real session,
lists remote files, checks chat echo and logs measured decoding statistics.
