# Demonstration media

Generate app screenshots, recordings, and admin console screenshots from the repository root. The Flutter recordings use widget tests. The console is served by a temporary local Docker container and captured with headless Chromium.

## Setup

- Install Flutter, Python 3.11 or newer, and `ffmpeg` with `ffprobe` and `libvpx-vp9`. MP4 encoding uses macOS VideoToolbox H.264 hardware.
- Download Noto Sans SC and set `KD_MEDIA_FONT` to its local TTF path. Keep the font outside tracked sources. [Noto Sans SC variable font](https://github.com/google/fonts/blob/main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf), [SIL Open Font License 1.1](https://github.com/google/fonts/blob/main/ofl/notosanssc/OFL.txt)
- Install Node.js 18 or newer and the Chromium headless shell for console capture and SVG frames. [Playwright browser setup](https://playwright.dev/docs/browsers#chromium-headless-shell)
- For console capture, use a local Docker engine. Build the server image from the same checkout, or set `KD_MEDIA_SERVER_IMAGE` to a matching image already present locally.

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
```

| Scene | Default variants | Output |
| --- | --- | --- |
| `desktop-fraud` | Chinese light, English dark | GIF, MP4, WebM, poster |
| `desktop-connect` | Chinese light | GIF, MP4, WebM, poster |
| `mobile-home` | Chinese and English, light and dark | PNG |
| `desktop-framed` | Chinese light | MP4 in the sample SVG frame |
| `admin` | Chinese and English, light and dark | Device list and session history PNGs |

`--locale` accepts `zh`, `en`, or `all`. `--theme` accepts `light`, `dark`, or `all`. Specify both to generate an individual variant. The manifest in `target/media/manifest.json` records each file's dimensions, duration, size in bytes, and SHA-256. It also records any GIF adjustments made to meet the 3,000,000-byte limit. Each run updates its generated files and adds their entries to the manifest.

The console starts with an empty temporary data directory, applies its migrations, and seeds SQLite while the server is stopped. It then serves the genuine admin UI on a loopback port. The device list includes a pending device, and the console contains completed direct and relay sessions and their audit entries.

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

Add the scene to `SCENES` in `build.py` to include it in the media command. To retain raw frames, run the widget test directly with a fresh output directory. Without `KD_MEDIA_DIR` the test is skipped.

```sh
export KD_MEDIA_DIR="$PWD/target/raw-demo"
export KD_MEDIA_SCENE=desktop-connect
export KD_MEDIA_LOCALE=zh
export KD_MEDIA_THEME=light
cd apps/desktop
flutter test --dart-define=KD_PRODUCT_NAME=KubeDesk test/media/scenes_test.dart
```

The scene directory contains `frame-000000.png` onward and `frames.json` with `fps`, the frame count in `frames`, and the zero-based `poster` index. Frame zero is at simulated time zero. Match the Flutter SDK, font file, and scene parameters to reproduce frame bytes.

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
