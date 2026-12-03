# Demonstration media

Generate app screenshots, recordings, and browser screenshots from the repository root. The Flutter recordings use widget tests. A temporary local Docker container serves both browser interfaces, which headless Chromium captures.

## Setup

- Install Flutter, Python 3.11 or newer, and `ffmpeg` with `ffprobe`, `libx264`, and `libvpx-vp9`. MP4 uses single-threaded x264 encoding with fixed settings, yuv420p, and faststart. Use the same encoder build and input frames to reproduce file hashes.
- Download Noto Sans SC and set `KD_MEDIA_FONT` to its local TTF path. Keep the font outside tracked sources. [Noto Sans SC variable font](https://github.com/google/fonts/blob/main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf), [SIL Open Font License 1.1](https://github.com/google/fonts/blob/main/ofl/notosanssc/OFL.txt)
- Install Node.js 18 or newer and the Chromium headless shell for browser capture and SVG frames. [Playwright browser setup](https://playwright.dev/docs/browsers#chromium-headless-shell)
- For browser capture, use a local Docker engine. Build the server image from the same checkout, or set `KD_MEDIA_SERVER_IMAGE` to a matching image already present locally.

```sh
npm ci --prefix tools/media
PLAYWRIGHT_SKIP_BROWSER_GC=1 tools/media/node_modules/.bin/playwright install --only-shell chromium
docker build -f deploy/docker/Dockerfile -t kubedesk-server:media .
export KD_MEDIA_FONT=/path/to/NotoSansSC.ttf
```

## Generate media

```sh
just media
python3 tools/media/build.py --only desktop-fraud
python3 tools/media/build.py --only desktop-fraud --locale all --theme all
python3 tools/media/build.py --only admin --locale en --theme dark
python3 tools/media/build.py --only web-connect
```

| Scene | Default variants | Output |
| --- | --- | --- |
| `desktop-fraud` | Chinese light, English dark | GIF, MP4, WebM, poster |
| `desktop-connect` | Chinese light | GIF, MP4, WebM, poster |
| `mobile-home` | Chinese and English, light and dark | PNG |
| `desktop-framed` | Chinese light | MP4 in the sample SVG frame |
| `admin` | Chinese and English, light and dark | Device list, session history, active sessions, approval drawer, policies, and audit PNGs |
| `web-connect` | Chinese and English, light | Web client connection page PNGs |

`--locale` accepts `zh`, `en`, or `all`. `--theme` accepts `light`, `dark`, or `all`. Specify both to generate an individual variant. The manifest in `target/media/manifest.json` records each file's dimensions, duration, size in bytes, and SHA-256, plus any GIF adjustments. Each run updates its generated files and adds their entries to the manifest.

The server applies its migrations in a temporary data directory. The script seeds SQLite while the container is stopped, then signs in using the demo administrator's password and a server-verified TOTP code. Playwright sets the demo devices' `online` flags on local device reads and appends one demo item to the first page of active sessions. The history, pending device, policy, and audit records come from the server. The audit capture filters to the date of the seeded events. The approval screenshot shows the action before the script exercises it on the local server. The web client connection page shows the demo device ID entered in the form.

## Write a scene

Register the scene with `mediaScene` in the desktop or mobile `test/media/scenes_test.dart`. Give `MediaSpec` a logical size, pixel ratio, FPS, duration, and an optional poster time. For touch scenes set `touch: true`. Mount the app widgets through `run.mount` using the app theme and localizations. Use `run.startClient` to initialize `MockOptions.demo` in the requested language, and use `client.options.now` for widgets that accept a clock.

```dart
final field = find.byType(TextField).first;
final peerId = client.currentRecentConnections[1].peerId;
await run.wait(const Duration(milliseconds: 500));
await run.moveTo(field);
await run.click();
await run.type(field, peerId);
await run.wait(const Duration(seconds: 1));
```

`place(Offset(x, y))` sets the starting position in logical pixels. `moveTo` interpolates to a widget center. `click()` uses the current position, or accepts a finder for an immediate click at its center. Mouse movement sends hover events. Touch scenes show a touch indicator and send a tap on `click`. Each click or tap starts a ripple. `wait`, `moveTo`, and `type` advance simulated time. `beforeFrame` can refresh the mock desktop before capture. The recorder fills the remaining duration after the script finishes.

The demo has Mia Chen / 林悦, Leo Zhou / 周远, and `server.desk.usekube.com`. The recent list and address book include these four devices.

| ID | Platform | English | 中文 |
| --- | --- | --- | --- |
| `m12345678` | macOS | Design MacBook | 设计部的 MacBook |
| `w23456789` | Windows | Front Desk PC | 前台电脑 |
| `a34567890` | Android | Mia's Phone | 林悦的手机 |
| `x45678901` | Linux | Lab Server | 机房服务器 |

The first three are online in the Flutter mock. The initial one-time password is `m3k8p7`. The console reads the same device and person names from the Dart fixture.

To retain raw frames, run the widget test directly with a fresh output directory. Without `KD_MEDIA_DIR` the test is skipped.

```sh
export KD_MEDIA_DIR="$PWD/target/raw-demo"
export KD_MEDIA_SCENE=desktop-connect
export KD_MEDIA_LOCALE=zh
export KD_MEDIA_THEME=light
cd apps/desktop
flutter test --dart-define=KD_PRODUCT_NAME=KubeDesk test/media/scenes_test.dart
```

The scene directory contains `frame-000000.png` onward and `frames.json` with `fps`, the frame count in `frames`, and the zero-based `poster` index. Frame zero is at simulated time zero. Match the Flutter SDK, font file, and scene parameters to reproduce frame bytes.

## Declare and export a scene

Add one file to `tools/media/scenes/` named `<scene>.json`. The filename stem is the value for `--only` and the default Flutter scene name. Here is a Flutter scene declaration.

```json
{
  "app": "desktop",
  "variants": [["zh", "light"], ["en", "light"]],
  "formats": ["mp4", "webm", "png", "gif"],
  "website": {
    "slot": "hero",
    "ratio": "16:9",
    "width": 1920,
    "height": 1080,
    "fit": "pad",
    "pad_color": "#20242c"
  },
  "readme": ["gif"]
}
```

- Declare the website slot and exact pixel dimensions. `crop` fits and center-crops the source, while `pad` centers it on the `#RRGGBB` background specified by `pad_color`. Both preserve source proportions. Website video declarations include `png` for the poster and use even dimensions.
- Use `source` to reuse a named recording in the same Flutter app, and `template` for a frame template path relative to the repository root. Use `still` to name a PNG other than `poster.png`.
- For an independent recorder, replace `app` with `command`, an array such as `["python3", "tools/media/capture/record.py"]`. It runs from the repository root for each selected language and theme after the selected Flutter and browser captures. It receives `KD_MEDIA_DIR`, `KD_MEDIA_SCENE`, `KD_MEDIA_LOCALE`, `KD_MEDIA_THEME`, and `KD_MEDIA_FONT`. Write the PNG sequence and `frames.json` under `$KD_MEDIA_DIR/$KD_MEDIA_SCENE`. For a still image, write one frame and set its poster index to zero. Composition scripts can read this run's captures from `KD_MEDIA_ASSETS`, using the same paths as in `target/media/`. When running only the composition scene, build its inputs first and read them from `target/media/`.
- Set `website.source_only` to `true` for a component of a larger asset. It keeps its native resolution and is available under `target/media/` for composition. The framed desktop sample, phone home, and web client connection page supply components for `platforms`. For an example of a browser declaration, see [admin.json](scenes/admin.json).

Build the desired scenes, then give export both repository roots.

```sh
just media
python3 tools/media/build.py export --site-root ../website --repo-root .
```

Website media goes to `public/media/` as `<slot>.mp4`, `<slot>.webm`, and `<slot>.png` for the formats present. English variants add `.en` before the extension. Export uses one declared theme per language, preferring light when available. `readme` selects the GIF and PNG files to copy to `docs/media/`, using the same names. GIF encoding limits width to 960 pixels and file size to 3,000,000 bytes, reducing frame rate and then size as needed.

To export one scene, use `export --only <scene>` and build its declared variants first. If two scenes target the same output name, select the scene you want to export or update the declarations to choose one publisher for that slot.

## Compose clips

A template JSON file references a PNG or SVG relative to the JSON. Provide a transparent screen opening and describe its rectangle in pixels measured from the top left. For SVG, set integer `width` and `height` on the root. The clip is fitted within the opening with its aspect ratio preserved. [Sample template](templates/desktop.json)

```json
{
  "image": "desktop.svg",
  "screen": { "x": 36, "y": 36, "width": 1160, "height": 820 }
}
```

```sh
python3 tools/media/compose.py frame target/raw-demo/desktop-connect \
  --template tools/media/templates/desktop.json --output target/framed-frames
python3 tools/media/compose.py side-by-side left.mp4 right.webm \
  --height 720 --fps 24 --output target/paired-frames
python3 tools/media/encode.py target/paired-frames --output target/paired-media
```

The side-by-side command accepts video files or recorded frame directories in either position. It fits both clips to the specified height, starts both at time zero, and ends at the shorter clip. Both composition commands write a PNG sequence and `frames.json` to an empty directory. The encoder reads that sequence and writes GIF, MP4, WebM, and a poster to a separate empty directory. Use `--formats webm png` to select formats.

Run the script tests with `python3 -m unittest discover -s tools/media`.
