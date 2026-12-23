# Demonstration media

Generate app screenshots, recordings, and browser screenshots from the repository root. The Flutter recordings use widget tests. A temporary local Docker container serves both browser interfaces, which headless Chromium captures.

## Setup

- Install Flutter, Python 3.11 or newer, and `ffmpeg` with `ffprobe`, `libx264`, and `libvpx-vp9`. MP4 uses single-threaded x264 encoding with fixed settings, yuv420p, and faststart. Use the same encoder build and input frames to reproduce file hashes.
- For animated WebP, install libwebp's `img2webp` and `webpmux` tools.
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
python3 tools/media/build.py --only scam-warning
python3 tools/media/build.py --only scam-warning --locale all --theme all
python3 tools/media/build.py --only admin --locale en --theme dark
python3 tools/media/build.py --only web-connect
```

| Scene | Website slot | Output |
| --- | --- | --- |
| `hero` | `hero` | 16:9 video, laptop frame: connect, the other side allows, work on the remote desktop |
| `hero-short` | `hero-short` | The same story, shorter, as a README GIF |
| `platforms` | `platforms` | PNG: desktop session, phone home and web client side by side in device frames |
| `connect-paths` | `connect-paths` | 16:10 video: LAN, hole-punched and relayed paths, then automatic selection |
| `scam-warning` | `scam-warning` | 4:3 video: the first-contact warning, countdown, and Allow |
| `remote-desktop` | `remote-desktop` | 16:10 video: tiled displays, tabs, clipboard, file transfer |
| `match-window` | `match-window` | 16:10 video at 30 fps on a split stage, your window on the left and the screens of the controlled Mac on the right: the picture has bars, the display menu switch makes a virtual screen the size of the window, and the corner of the window is dragged to a wide, a tall and a square shape, each time the screen follows once the hand rests |
| `match-window-short` | `match-window-short` | The same in 8 seconds, as a README WebP |
| `remote-app` | `remote-app` | 16:10 video at 30 fps on a split stage, your Windows computer on the left and the Mac it controls on the right: an app of the Mac is chosen from the display menu, its window moves to a screen the Mac keeps out of sight and opens as a window of its own on the Windows desktop with a button on the task bar, text typed into it appears on the Mac's stage, then a second app opens and is put beside the first |
| `remote-app-short` | `remote-app-short` | The same in 8 seconds, with the notes already open: the browser opens and is put beside them, as a README WebP; it also makes the GIF for sharing |
| `kvm` | `kvm` | 16:10 video at 30 fps on a stage: a Windows computer and a Mac side by side on one desk with a single keyboard and mouse in front of the Windows one, the real arrangement view of keyboard and mouse sharing with the Mac dragged level with the Windows screen, the pointer leaves the right edge of the Windows screen and comes in at the same height on the Mac with the hand-over notices on both, text typed on the desk keyboard appears in a note on the Mac, then the pointer goes back |
| `kvm-short` | `kvm-short` | The same in 8 seconds without the arrangement, as a README WebP; it also makes the GIF for sharing |
| `second-screen` | `second-screen` | 16:10 video at 30 fps on a stage: a Mac on the left and a tablet on a stand on the right, on one desk. The tablet shows its code under Receive casts, the Mac makes it a second screen from the Nearby devices page (the side, the code, the dialog that says it is a second screen), the tablet lights up with the other half of the desktop, a window is dragged across the edge of the Mac's screen onto it, and a finger taps a button and two fingers scroll the window there |
| `second-screen-short` | `second-screen-short` | The same in 8 seconds with the tablet already a second screen: the window is dragged onto it and two fingers scroll it, as a README WebP; it also makes the GIF for sharing |
| `collaboration` | `collaboration` | 16:10 video at 30 fps on a stage: a second person joins, a named pointer, the request for control and Allow, who is operating, annotations in two colours |
| `collaboration-short` | `collaboration-short` | The same in 8 seconds, as a README WebP |
| `cast` | `cast` | 16:10 video at 30 fps on a split stage, a Windows laptop on the left and a Mac screen in a meeting room on the right: the screen shows its cast code, the laptop picks it under Nearby devices, chooses the slides window and types the code, the screen goes full screen with that window, and a page turned on the laptop turns on the screen |
| `cast-short` | `cast-short` | The same in 8 seconds, with the page of Nearby devices already open: pick the screen, type the code, the window fills the screen, turn a page, as a README WebP; it also makes the GIF for sharing |
| `window-bar` | `window-bar` | 16:10 video at 30 fps on a stage: the window of a Mac app on a Windows desktop has the capsule over its title, the thin bar is chosen in its real menu and the title is clear, the bar changes with a weak network and comes out with the buttons under the pointer, then the camera goes to the app's own window, where the system title bar and the tabs of earlier versions become one bar |
| `window-bar-short` | `window-bar-short` | The same in 9 seconds without the network and the app's own window, as a README WebP |
| `system-rdp` | `system-rdp` | 16:10 video at 30 fps on a stage, your computer on the left and a Windows PC with no public address on the right: the PC is opened with the system's Remote Desktop from its real device menu, a tunnel grows between the two, the account of the PC is typed into a generic client window, and an entry is changed on its desktop while its own screen is locked |
| `system-rdp-short` | `system-rdp-short` | The same in 9 seconds, as a README WebP |
| `admin-qr` | `admin-qr` | 16:10 video at 30 fps on a stage: the console opened from outside the network shows only a code, the phone scans it, asks twice, and the browser enters |
| `admin-qr-short` | `admin-qr-short` | The same in 8 seconds, as a README WebP |
| `admin-login` | — | Browser captures of the sign-in views that `admin-qr` reads |
| `macos-virtual-display` | `macos-virtual-display` | 16:10 video: a virtual display is added and switched to |
| `mobile-touch` | `mobile-touch` | 4:3 video: touchpad and direct touch on a phone, workspace |
| `mobile-scrollbar` | `mobile-scrollbar` | 16:10 video at 30 fps on a stage: a phone held sideways controls a long page, one finger moves the cursor and the page stays, the bar at the right edge scrolls with momentum after a flick, an arrow tap is a small step and a held arrow keeps going, then the bar is lit up |
| `mobile-scrollbar-short` | `mobile-scrollbar-short` | The same in 8 seconds, as a README WebP |
| `phone-app` | `phone-app` | 16:10 video at 30 fps on a stage: a whole Mac desktop is too small on a phone, so the phone opens only the notes app, whose window moves to a hidden screen of the phone's shape; the text cursor stays in view above the keyboard, and the app follows when the phone is turned |
| `phone-app-short` | `phone-app-short` | The same in 8 seconds without turning the phone, as a README WebP |
| `takeover` | `takeover` | 16:10 video at 30 fps on a stage: a PC at work still uses an app of the Mac at home, the phone, connected with the fixed password, takes over after one question, the PC is told who disconnected it, and the app goes on on the phone |
| `takeover-short` | `takeover-short` | The same in 8 seconds from the list of apps on, as a README WebP |
| `phone-switch` | `phone-switch` | 16:10 video at 30 fps on a stage: a phone held sideways is connected to a Mac, a front desk computer and a server, a finger ticks an entry on the Mac, the switch button and a card bring the front desk to the phone and a visitor is checked in, then the same way back to the Mac, where the entry is still ticked |
| `phone-switch-short` | `phone-switch-short` | The same in 8 seconds, starting with the switch button, as a README WebP |
| `phone-resume` | `phone-resume` | 16:10 video at 30 fps on a stage: a phone writes a speech on a Mac, a message takes it to a chat, a clock runs on by five minutes and the connection is lost, back in the app the session is restored without a password, and the text goes on in the same line |
| `phone-resume-short` | `phone-resume-short` | The same in 8 seconds, starting with the message, as a README WebP |
| `admin-console` | `admin-console` | PNG: the device list in a browser frame |
| `agent-interface` | `agent-interface` | 4:3 video: agent access on the host, paused by local input |
| `platform-desktop`, `mobile-home`, `web-connect`, `admin` | `platforms`, `admin-console` | Source captures for the two composite images; they stay at native size |

All video and image scenes are in Chinese and English, light theme. `--locale` and `--theme` override that.

`--locale` accepts `zh`, `en`, or `all`. `--theme` accepts `light`, `dark`, or `all`. Specify both to generate an individual variant. The manifest in `target/media/manifest.json` records each file's dimensions, duration, size in bytes, and SHA-256, plus GIF adjustments and the selected WebP quality and frame rate. Each run updates its generated files and adds their entries to the manifest.

The server applies its migrations in a temporary data directory. The script seeds SQLite while the container is stopped, then signs in using the demo administrator's password and a server-verified TOTP code. Playwright sets the demo devices' `online` flags on local device reads and appends one demo item to the first page of active sessions. The history, pending device, policy, and audit records come from the server. The audit capture filters to the date of the seeded events. The approval screenshot shows the action before the script exercises it on the local server. The web client connection page shows the demo device ID entered in the form.

## Write a scene

Register the scene with `mediaScene` in the desktop or mobile `test/media/scenes_test.dart`. Give `MediaSpec` a logical size, pixel ratio, FPS, duration, and an optional poster time. For touch scenes set `touch: true`. Mount the app widgets through `run.mount` using the app theme and localizations. Use `run.startClient` to initialize `MockOptions.demo` in the requested language, and use `client.options.now` for widgets that accept a clock.

The demo clock stands at 24 November 2026 and shows 10:08 on every machine. The remote desktop is drawn by the mock peer in the style of its operating system: a design file, a spreadsheet, a chat and a folder, all fictional (`flutter_packages/kd_bridge/lib/src/mock/mock_demo_desktop.dart`). `DemoLayout` gives their positions in remote pixels, and `remotePoint` in the scene support turns them into window coordinates.

Recording sizes follow the frame template. The window is 1120 x 700 logical pixels. With pixel ratio 1.2 it fills the opening of `laptop-hero` (1344 x 840), and with 8/7 the opening of `laptop` (1280 x 800). The phone is 330 x 715 at 1.2, which fills the 396 x 858 opening of `phone`. Choose sizes whose product with the pixel ratio is exact, because the capture rounds up. Besides `wait`, `moveTo`, `click` and `type`, the recorder has `clickOn` and `clickAtPoint` (travel, rest, click), `typeKeys` (key presses for the remote desktop), `swipe`, `twoFingers`, `hold` for touch, `animate` for content the script moves itself, and `run.mount(..., overlay:)` for a second screen drawn above dialogs.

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
export KD_MEDIA_SCENE=hero
export KD_MEDIA_LOCALE=zh
export KD_MEDIA_THEME=light
cd apps/desktop
flutter test --dart-define=KD_PRODUCT_NAME=KubeDesk test/media/scenes_test.dart
```

The scene directory contains `frame-000000.png` onward and `frames.json` with `fps`, the frame count in `frames`, and the zero-based `poster` index. Frame zero is at simulated time zero. Match the Flutter SDK, font file, and scene parameters to reproduce frame bytes.

## Move the camera

Use `run.camera.focus(finder)` to center on a widget or `run.camera.focusRect(rectGetter)` to frame an area. The getter runs after layout on each captured frame and returns a rectangle in logical pixels relative to the recording's top-left corner. Return `null` while a target is missing to hold its last position. A new target starts the move when it first appears.

Both focus calls accept `zoom` (default 2, minimum 1), `duration` (default 700 ms), `dim` and `vignette` (opacities from 0 to 1), and `blur` (Gaussian sigma in logical output pixels). The dim and blur feather around the target. All three effects default to zero and fade with the move. Call `run.camera.reset(duration: …)` to return to the full frame.

Camera commands return immediately. Pointer actions and waits advance the same clock as the camera, and a zero duration cuts immediately. The camera uses easeInOutCubic and logarithmic zoom, stays within the recording, and renders at the original output size.

```dart
run.camera.focus(
  find.byType(CollaborationToasts),
  zoom: 2.4,
  dim: 0.3,
  duration: const Duration(milliseconds: 850),
);
await run.moveToPoint(const Offset(560, 330));
final flag = find.descendant(
  of: find.byKey(ValueKey('collab-pointer-$guestId')),
  matching: find.byType(NameFlag),
);
run.camera.focusRect(
  () => flag.evaluate().isEmpty ? null : run.tester.getRect(flag),
  zoom: 2.4,
);
await run.wait(const Duration(seconds: 2));
run.camera.reset();
```

Pass `rasterScale: 2` or `3` to `run.startClient` or `MockOptions.demo` for sharper mock desktop and workspace bitmaps in a close-up. The option defaults to 1 and preserves remote display dimensions and pointer coordinates. The recorder's arrow, touch marks, and click ripple normally scale with the crop. Set `fixedPointerSize: true` in `MediaSpec` to draw these after cropping at their original size. App-rendered cursors and participant names follow the crop.

Record camera scenes with `MediaSpec(fps: 30, ...)`. Their raw `frames.json` includes a `camera` list from the first command onward. Each entry records the frame index, center `[x, y]`, zoom, effect strengths, and the target `[x, y, width, height]` while focused.

The signature scenes stand the app on a stage instead of a device frame. [signature_stage.dart](../../apps/desktop/test/media/signature_stage.dart) draws the backdrop, a window with a shadow whose size a script can change, and `stageSpec` (1120 x 700 at 10/7, which is 1600 x 1000 pixels, at 30 fps). `CameraCues` starts camera moves at fixed times of the scene whatever the pointer is doing, and `lagging` makes the camera follow a moving target a little behind it. Each scene has a long version for the website and a short one of 8 seconds with one or two moves for the README. The window matching scene has a stage of its own, [match_split_stage.dart](../../apps/desktop/test/media/match_split_stage.dart): the app window on the left at 0.4 of its size, with menus opening inside it, and on the right the pictures the session itself draws for the controlled Mac, at the same scale per physical pixel, so that equal sizes look equal. The remote app scene has a split stage too, [remote_app_stage.dart](../../apps/desktop/test/media/remote_app_stage.dart): a Windows desktop on the left (a wallpaper and a task bar of its own, with the real window of the app and the real windows of the remote app standing on it, each in a navigator and an overlay of its own so that dialogs and menus stay inside it; `run.mount` takes the `MaterialApp.builder` for that), and on the right the Mac with the screens it keeps out of sight, one for each app. [remote_app_demo.dart](../../apps/desktop/test/media/remote_app_demo.dart) draws the fictional notes, browser and calendar windows and the Mac's screen once, and uses them for the pictures the pretend host sends, for the Mac's screen in the session and for the stage, so that the three agree. The second screen scene has a stage of its own as well, [second_screen_stage.dart](../../apps/desktop/test/media/second_screen_stage.dart): a Mac and a tablet on a stand stand on one desk, drawn at one scale per point, with the real window of the app on the Mac's screen (it is the navigator of the scene's `MaterialApp`, so that its dialogs stay inside it) and the page of receiving casts on the tablet's. [second_screen_demo.dart](../../apps/desktop/test/media/second_screen_demo.dart) draws the desktop that the two screens share (one wallpaper, a menu bar, a reference window and a chat window) once, and each screen shows the part of it that lies on it, so a window dragged over the edge is one drawing cut in two; the script moves the window, the fingers and the camera. See [the window matching scene](../../apps/desktop/test/media/match_window_scenes.dart), [the remote app scene](../../apps/desktop/test/media/remote_app_scenes.dart), [the second screen scene](../../apps/desktop/test/media/second_screen_scenes.dart), [the collaboration scene](../../apps/desktop/test/media/collaboration_scenes.dart), [the administrator sign-in scene](../../apps/mobile/test/media/admin_qr_scene.dart), which reads the `admin-login` captures through `browser_dependencies` and holds the phone in front of the browser, and [the scroll bar scene](../../apps/mobile/test/media/scroll_bar_scene.dart), which holds a phone sideways on the stage and shows it a long page from [a session of its own](../../apps/mobile/test/media/scroll_document.dart) that scrolls when the phone sends scrolling.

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
- Use `browser_dependencies` in a Flutter scene to list the browser scene names it reads. The browser captures run first for the language and theme being recorded, including when you select only the Flutter scene. Read the resulting PNGs from `KD_MEDIA_ASSETS`.
- For an independent recorder, replace `app` with `command`, an array such as `["python3", "tools/media/capture/record.py"]`. It runs from the repository root for each selected language and theme after the selected Flutter and browser captures. It receives `KD_MEDIA_DIR`, `KD_MEDIA_SCENE`, `KD_MEDIA_LOCALE`, `KD_MEDIA_THEME`, and `KD_MEDIA_FONT`. Write the PNG sequence and `frames.json` under `$KD_MEDIA_DIR/$KD_MEDIA_SCENE`. For a still image, write one frame and set its poster index to zero. Composition scripts can read this run's captures from `KD_MEDIA_ASSETS`, using the same paths as in `target/media/`. When running only the composition scene, build its inputs first and read them from `target/media/`.
- Set `website.source_only` to `true` for a component of a larger asset. It keeps its native resolution and is available under `target/media/` for composition. The framed desktop sample, phone home, and web client connection page supply components for `platforms`. For an example of a browser declaration, see [admin.json](scenes/admin.json).
- Set `gif` to override a scene's `min_fps`, `max_width`, or `max_bytes`. Defaults are 1 fps, 960 pixels, and 3,000,000 bytes. Set the minimum to the recording's fps to keep every frame and let the encoder reduce width to meet the byte limit. The camera sample keeps 30 fps and targets 2,500,000 bytes.
- Add `webp` to `formats` and use `"readme": ["webp"]` to publish an animated WebP. Record 6–8 seconds at 30 fps for a README animation. The encoder starts at up to 960 pixels wide and 30 fps. It preserves the recording's duration and reduces quality first, then frame rate down to 15 fps, then width, as needed to meet the 2,500,000-byte limit. Set `"webp": {"quality": 82}` to choose a starting lossy quality from 0 to 100. The default is 82, and quality retries stop at 45 or the starting quality, whichever is lower. Add `"keyframes": 15` to store a full picture every 15 frames when traces of moving things stay behind on smooth backgrounds; the file grows by about 15%. Add `"max_bytes": 3500000` for a scene with many camera moves, whose gradients would break into blocks at the quality that the default limit leaves.

Build the desired scenes, then give export both repository roots.

```sh
just media
python3 tools/media/build.py export --site-root ../website --repo-root .
```

Website media goes to `public/media/` as `<slot>.mp4`, `<slot>.webm`, and `<slot>.png` for the formats present. English variants add `.en` before the extension. Export uses one declared theme per language, preferring light when available. `readme` selects the GIF, WebP and PNG files to copy to `docs/media/`, using the same names. Link an exported animation from a repository README with `![Demo](docs/media/<slot>.webp)`.

To export one scene, use `export --only <scene>` and build its declared variants first. If two scenes target the same output name, select the scene you want to export or update the declarations to choose one publisher for that slot.

## Capture the administrator sign-in

Use a source-only declaration named `admin-login.json` for the four sign-in views. The browser viewport is 1440 × 900 and the PNGs are 4320 × 2700.

```json
{
  "captures": ["login-qr", "login-qr-approved", "login-password", "login-qr-devices"],
  "variants": [["zh", "light"], ["en", "light"]],
  "still": "login-qr-devices.png",
  "website": {
    "slot": "admin-login",
    "ratio": "16:10",
    "width": 4320,
    "height": 2700,
    "fit": "crop",
    "source_only": true
  }
}
```

The QR server allows only container loopback for password sign-in, so traffic from the Docker network gets the QR page. The browser displays a real challenge for the demonstration server. The recorder signs a separate administrator in with TOTP and submits the approval to the server. It captures the approved view and then lets the browser open the device list using the scan session. The password capture uses a separate container configuration that allows the browser's network.

Select `--only admin-login` to capture the source images on their own. Add `"browser_dependencies": ["admin-login"]` to a Flutter scene to capture them as part of its build. For `zh-light`, read `$KD_MEDIA_ASSETS/admin-login/zh-light/login-qr.png` during the recording. A standalone composition can read the corresponding `target/media/admin-login/zh-light/login-qr.png` after a build. The other views use the names above with `.png`; the corresponding English folder is `en-light`.

## Compose clips

A template JSON file references a PNG or SVG relative to the JSON. Provide a transparent screen opening and describe its rectangle in pixels measured from the top left. For SVG, set integer `width` and `height` on the root. The clip is fitted within the opening with its aspect ratio preserved. [Laptop frame](templates/laptop.json)

```json
{
  "image": "laptop.svg",
  "screen": { "x": 160, "y": 75, "width": 1280, "height": 800 }
}
```

```sh
python3 tools/media/compose.py frame target/raw-demo/hero \
  --template tools/media/templates/laptop-hero.json --output target/framed-frames
python3 tools/media/compose.py side-by-side left.mp4 right.webm \
  --height 720 --fps 24 --output target/paired-frames
python3 tools/media/encode.py target/paired-frames --output target/paired-media
```

The side-by-side command accepts video files or recorded frame directories in either position. It fits both clips to the specified height, starts both at time zero, and ends at the shorter clip. Both composition commands write a PNG sequence and `frames.json` to an empty directory. The encoder reads that sequence and writes GIF, MP4, WebM, and a poster to a separate empty directory. Use `--formats webm png` to select formats or `--formats webp --webp-quality 82` for a WebP animation.

Run the script tests with `python3 -m unittest discover -s tools/media`.
