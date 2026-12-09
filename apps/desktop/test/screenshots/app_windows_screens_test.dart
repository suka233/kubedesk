// Renders reference images of a remote app shown as windows of its own: two windows and
// a menu that reaches out of one of them, on a stand-in for the desktop of Windows; a close-up
// of the corners of a window, with and without the cut; the toolbar; and a window the other
// computer has paused. In Chinese light and dark and in English light. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
//
// A native window of the app is drawn here by its content and a plain shadow: what the system
// puts around a window (the shadow, the task bar) is a stand-in, marked in the code. Every
// pixel inside a window is the real thing: the real view, with the mock Mac's picture.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';

import '../features/session/app_windows/_seamless_harness.dart'
    show SeamlessMac, SeamlessRig, popup, window;
import '_shot_support.dart';

const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

/// The size of the stand-in desktop of Windows, in logical pixels (the screen has two
/// pixels to each).
const _desktop = Size(1180, 640);
const _taskbar = 44.0;

/// The icon of the app, drawn here and encoded as a PNG, as the other computer sends it.
Future<Uint8List> _appIcon() async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final body = RRect.fromRectAndRadius(
    const Rect.fromLTWH(10, 10, 108, 108),
    const Radius.circular(26),
  );
  canvas.drawRRect(body, Paint()..color = const Color(0xFFF7C948));
  canvas.drawRRect(
    RRect.fromRectAndRadius(const Rect.fromLTWH(10, 10, 108, 30), const Radius.circular(26)),
    Paint()..color = const Color(0xFFE8A91B),
  );
  for (var i = 0; i < 3; i++) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(30, 56 + i * 20.0, i == 2 ? 44 : 68, 8),
        const Radius.circular(4),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.9),
    );
  }
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

SeamlessMac _mac(Locale locale, {required bool dark}) => SeamlessMac(
  appView: MockAppViewOptions(
    initialWindows: const [],
    windowFontFamily: 'KdShot',
    chinese: locale.languageCode == 'zh',
    windowsDark: dark,
  ),
  peerId: '482 113 906',
  peerName: locale.languageCode == 'zh' ? '设计部的 MacBook' : "Design team's MacBook",
);

/// The stand-in for a native window: its content over a plain shadow.
class _Native extends StatelessWidget {
  const _Native({required this.at, required this.size, required this.child});

  final Offset at;
  final Size size;
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(
    left: at.dx,
    top: at.dy,
    width: size.width,
    height: size.height,
    child: DecoratedBox(
      // A hairline where the window ends, and nothing else: the shadow of a window is the
      // system's, and is not drawn here.
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        border: Border.all(color: const Color(0x1F000000), width: 0.5),
      ),
      child: child,
    ),
  );
}

/// The stand-in for the desktop and the task bar of Windows.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.dark, required this.buttons, this.child});

  final bool dark;
  final List<(Uint8List?, String, bool)> buttons;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF2F2F2) : const Color(0xFF1A1A1A);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF16213A), Color(0xFF2B3E66)]
              : const [Color(0xFFBFD7F2), Color(0xFFE8DDF4)],
        ),
      ),
      child: Stack(
        children: [
          ?child,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: _taskbar,
            child: ColoredBox(
              color: dark ? const Color(0xE6202020) : const Color(0xE6F3F3F3),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final (icon, title, active) in buttons)
                    Container(
                      width: 168,
                      height: 36,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: active ? ink.withValues(alpha: 0.12) : ink.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(6),
                        border: Border(
                          bottom: BorderSide(
                            color: active ? const Color(0xFF4C8DFF) : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (icon != null)
                            Image.memory(
                              icon,
                              width: 20,
                              height: 20,
                              filterQuality: FilterQuality.medium,
                            ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontFamily: 'KdShot', fontSize: 12, color: ink),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Scene {
  _Scene(this.rig, this.icon);

  final SeamlessRig rig;
  final Uint8List icon;
}

Future<_Scene> _start(
  WidgetTester tester,
  Locale locale, {
  required List<AppViewWindow> windows,
  bool dark = false,
}) async {
  final png = (await tester.runAsync(_appIcon))!;
  final app = WorkspaceApp(
    id: 2,
    name: locale.languageCode == 'zh' ? '备忘录' : 'Notes',
    running: true,
    launchable: true,
    identifier: 'com.example.Notes',
    iconPng: png,
  );
  final session = _mac(locale, dark: dark);
  final rig = SeamlessRig.create(session: session);
  unawaited(
    rig.app.open(app, controls: rig.controls, title: (name) => name),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  session.simulateAppViewWindows(windows);
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  return _Scene(rig, png);
}

/// Says where each native window is: logical pixels of the desktop, the screen has two
/// pixels to each.
void _place(SeamlessRig rig, Map<int, Offset> at) {
  for (final entry in at.entries) {
    rig.host.moved(rig.view(entry.key), entry.value * 2);
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

String _t(Locale locale, String zh, String en) => locale.languageCode == 'zh' ? zh : en;

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    final dark = brightness == Brightness.dark;

    /// Two windows, the second in front and the one the keyboard is in, and a menu of the
    /// first that hangs out of it.
    Future<_Scene> twoWindows(WidgetTester tester, {bool menu = true}) async {
      final scene = await _start(
        tester,
        locale,
        dark: dark,
        windows: [
          window(
            1,
            title: _t(locale, '备忘录 — 本周', 'Notes — This week'),
            width: 1000,
            height: 640,
            x: 20,
            y: 20,
            z: 1,
          ),
          window(
            2,
            title: _t(locale, '备忘录设置', 'Notes Settings'),
            width: 640,
            height: 420,
            x: 420,
            y: 190,
            z: 0,
            active: true,
          ),
          // A menu of the first window that hangs out below it.
          if (menu) popup(7, parent: 1, x: 20 + 300, y: 20 + 270, width: 340, height: 230),
        ],
      );
      _place(scene.rig, const {1: Offset(40, 36), 2: Offset(560, 250)});
      await _settle(tester);
      scene.rig.host.activatedBy(scene.rig.view(2));
      await _settle(tester);
      return scene;
    }

    Future<void> pumpDesktop(WidgetTester tester, _Scene scene, {bool withMenu = true}) async {
      shotSize(tester, _desktop);
      final windows = scene.rig.windows;
      final a = windows.windowById(1)!;
      final b = windows.windowById(2)!;
      Size logical(AppLocalWindow w) => Size(w.info.widthPx / 2, w.info.heightPx / 2);
      await tester.pumpWidget(
        shotApp(
          _Backdrop(
            dark: dark,
            buttons: [
              (scene.icon, a.info.title, false),
              (scene.icon, b.info.title, true),
            ],
            child: Stack(
              children: [
                _Native(
                  at: a.screenPosition! / 2,
                  size: logical(a),
                  child: AppWindowView(windows: windows, window: a),
                ),
                if (withMenu)
                  for (final menu in windows.popups)
                    _Native(
                      at: menu.screenPosition! / 2,
                      size: Size(menu.info.widthPx / 2, menu.info.heightPx / 2),
                      child: AppPopupView(windows: windows, popup: menu),
                    ),
                _Native(
                  at: b.screenPosition! / 2,
                  size: logical(b),
                  child: AppWindowView(windows: windows, window: b),
                ),
              ],
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _settle(tester);
    }

    testWidgets('two windows and a menu that hangs out of one, $tag', (tester) async {
      final scene = await twoWindows(tester);
      await pumpDesktop(tester, scene);
      await saveShot(tester, 'windows-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the corners of a window, close up, $tag', (tester) async {
      final scene = await _start(
        tester,
        locale,
        dark: dark,
        windows: [
          window(
            1,
            title: _t(locale, '备忘录 — 本周', 'Notes — This week'),
            width: 800,
            height: 560,
            x: 0,
            y: 0,
            active: true,
          ),
        ],
      );
      _place(scene.rig, const {1: Offset(0, 0)});
      scene.rig.host.activatedBy(scene.rig.view(1));
      await _settle(tester);
      final w = scene.rig.windows.windowById(1)!;
      final stream = w.info.streamId!;
      // What the other computer sends: the picture, black outside the corners of the window.
      final raw = scene.rig.session.displayAccess!.latestFrameForDisplay(stream)!;
      const zoom = 5.0;
      const patch = Size(150, 100); // physical pixels of the window shown at the corners
      Widget panel(String label, Widget content, {Alignment at = Alignment.topLeft}) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: patch.width * zoom / 2,
            height: patch.height * zoom / 2,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF2B3E66) : const Color(0xFFBFD7F2),
              border: Border.all(color: dark ? Colors.white24 : Colors.black26),
            ),
            child: ClipRect(
              child: OverflowBox(
                alignment: at,
                maxWidth: double.infinity,
                maxHeight: double.infinity,
                child: Transform.scale(scale: zoom, alignment: at, child: content),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: patch.width * zoom / 2,
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'KdShot',
                fontSize: 13,
                color: dark ? Colors.white : const Color(0xFF1A1A1A),
              ),
            ),
          ),
        ],
      );
      shotSize(tester, const Size(820, 420));
      final size = Size(w.info.widthPx / 2, w.info.heightPx / 2);
      // The raw picture at one pixel to the pixel, as the window shows it; the window view as it is.
      Widget rawPicture() => SizedBox.fromSize(
        size: size,
        child: RawImage(image: raw, fit: BoxFit.fill, filterQuality: FilterQuality.none),
      );
      Widget shown() => SizedBox.fromSize(
        size: size,
        child: AppWindowView(windows: scene.rig.windows, window: w),
      );
      await tester.pumpWidget(
        shotApp(
          ColoredBox(
            color: dark ? const Color(0xFF16213A) : const Color(0xFFE9EEF5),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      panel(
                        _t(locale, '对方发来的画面：四角是黑的', 'What the other computer sends: black corners'),
                        rawPicture(),
                      ),
                      const SizedBox(width: 24),
                      panel(
                        _t(
                          locale,
                          '本地窗口：圆角外透明，圆角内没有黑色',
                          'The window here: nothing outside the corners, no black inside',
                        ),
                        shown(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _settle(tester);
      await saveShot(tester, 'corners-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar of the window the user is in, $tag', (tester) async {
      final scene = await twoWindows(tester, menu: false);
      await pumpDesktop(tester, scene, withMenu: false);
      final zone = find.byKey(const ValueKey('app-view-reveal-zone'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(zone));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'toolbar-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('a window the other computer paused, and a reminder, $tag', (tester) async {
      final scene = await _start(
        tester,
        locale,
        dark: dark,
        windows: [
          window(
            1,
            title: _t(locale, '备忘录 — 本周', 'Notes — This week'),
            width: 800,
            height: 520,
            x: 0,
            y: 0,
            z: 0,
            active: true,
          ),
          window(
            2,
            title: _t(locale, '备忘录 — 归档', 'Notes — Archive'),
            width: 640,
            height: 420,
            x: 0,
            y: 0,
            z: 1,
            stream: null,
          ),
        ],
      );
      _place(scene.rig, const {1: Offset(40, 30), 2: Offset(480, 150)});
      scene.rig.host.activatedBy(scene.rig.view(1));
      await _settle(tester);
      scene.rig.session.simulateAppViewNotice(
        AppViewNoticeKind.foregroundChanged,
        appName: _t(locale, '备忘录', 'Notes'),
        owner: _t(locale, '访达', 'Finder'),
      );
      shotSize(tester, const Size(1000, 560));
      final windows = scene.rig.windows;
      final a = windows.windowById(1)!;
      final b = windows.windowById(2)!;
      await tester.pumpWidget(
        shotApp(
          _Backdrop(
            dark: dark,
            buttons: [(scene.icon, a.info.title, true), (scene.icon, b.info.title, false)],
            child: Stack(
              children: [
                _Native(
                  at: a.screenPosition! / 2,
                  size: Size(a.info.widthPx / 2, a.info.heightPx / 2),
                  child: AppWindowView(windows: windows, window: a),
                ),
                _Native(
                  at: b.screenPosition! / 2,
                  size: Size(b.info.widthPx / 2, b.info.heightPx / 2),
                  child: AppWindowView(windows: windows, window: b),
                ),
              ],
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, 'paused-$tag');
      await _end(tester);
    }, skip: !canShoot);
  }
}
