// Renders reference images of the window of a remote app: the window as it is (no tab
// strip, no bar over the picture), its toolbar out, the three reminders, the window while
// the other computer follows a new size, the title of a window on macOS, and the card shown
// while the app opens, in Chinese light and dark and in English light. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
//
// The title bar of a window on Windows is drawn by the system, which a widget test has no
// way to render: a plain stand-in is drawn above the window in these pictures (marked in
// the code), and three round buttons stand in for the window buttons of macOS.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import '../windowing/pump.dart' show macChrome;
import '_shot_support.dart';

/// The three ways each picture is taken.
const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

/// The content of the window: the shape of the screen of the other computer, so that the
/// picture fills it.
const _content = Size(960, 540);

/// The stand-in for the title bar of a window on Windows.
const _captionHeight = 32.0;

const _windowsCaps = WindowCapabilities(platform: 'windows', multiView: true);

/// The icon of Chrome, drawn here and encoded as a PNG, as the other computer sends it.
Future<Uint8List> _chromeIcon() async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  const center = Offset(size / 2, size / 2);
  final disc = Rect.fromCircle(center: center, radius: 58);
  canvas.drawCircle(center, 58, Paint()..color = const Color(0xFFEA4335));
  canvas.drawArc(disc, 0.5, 2.1, true, Paint()..color = const Color(0xFF34A853));
  canvas.drawArc(disc, 2.6, 2.1, true, Paint()..color = const Color(0xFFFBBC05));
  canvas.drawCircle(center, 28, Paint()..color = Colors.white);
  canvas.drawCircle(center, 21, Paint()..color = const Color(0xFF4285F4));
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// A Mac whose resize waits for the test, once [hold] is set.
class _Mac extends MockRemoteSession {
  _Mac(Locale locale, {required List<WorkspaceApp> apps})
    : super(
        options: MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(apps: apps),
        ),
        sessionId: 'shot-window',
        peerId: '482 113 906',
        peerName: locale.languageCode == 'zh' ? '设计部的 MacBook' : "Design team's MacBook",
        peerPlatform: DevicePlatform.macos,
      );

  Completer<void>? hold;
  Completer<void>? openGate;

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    await openGate?.future;
    return super.startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) async {
    await hold?.future;
    return super.resizeAppView(size, appViewId: appViewId);
  }
}

/// What stands in for the title bar of a window on Windows.
class _Caption extends StatelessWidget {
  const _Caption({required this.title, required this.icon, required this.dark});

  final String title;
  final Uint8List icon;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF2F2F2) : const Color(0xFF1A1A1A);
    return Container(
      height: _captionHeight,
      color: dark ? const Color(0xFF202020) : const Color(0xFFF3F3F3),
      child: Row(
        children: [
          const SizedBox(width: 10),
          Image.memory(icon, width: 16, height: 16, filterQuality: FilterQuality.medium),
          const SizedBox(width: 10),
          Text(
            title,
            style: TextStyle(fontFamily: 'KdShot', fontSize: 12, color: ink),
          ),
          const Spacer(),
          for (final glyph in [Icons.remove, Icons.crop_square, Icons.close])
            SizedBox(
              width: 46,
              height: _captionHeight,
              child: Icon(glyph, size: 14, color: ink),
            ),
        ],
      ),
    );
  }
}

/// The three window buttons of a window on macOS, over the slim title.
class _TrafficLights extends StatelessWidget {
  const _TrafficLights();

  @override
  Widget build(BuildContext context) => const Positioned(
    left: 16,
    top: 14,
    child: Row(
      children: [
        _Light(Color(0xFFFF5F57)),
        SizedBox(width: 8),
        _Light(Color(0xFFFEBC2E)),
        SizedBox(width: 8),
        _Light(Color(0xFF28C840)),
      ],
    ),
  );
}

class _Light extends StatelessWidget {
  const _Light(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 12,
    height: 12,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _Window {
  _Window(this.session, this.ws, this.window, this.appView);

  final _Mac session;
  final Workspace ws;
  final WindowState window;
  final SessionAppView appView;
}

/// The window of the remote app of [session]: the real shell of a window with the real
/// page, with the system's title bar stood in for. With [open] false the app is not asked
/// for yet (the opening card shows).
Future<_Window> _pumpWindow(
  WidgetTester tester,
  _Mac session, {
  required Locale locale,
  required Brightness brightness,
  required Uint8List icon,
  required WorkspaceApp app,
  Size content = _content,
  bool mac = false,
  bool open = true,
}) async {
  final l = lookupAppLocalizations(locale);
  final host = FakeWindowHost(caps: mac ? macChrome : _windowsCaps)
    ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
  final ws = Workspace(host: host);
  Workspace.instance = ws;
  await ws.init();
  addTearDown(() => Workspace.instance = Workspace(host: FakeWindowHost()));
  final title = l.appViewWindowTitle(app.name);
  await ws.openAppViewWindow(session, title: title, icon: icon, onClose: () {});
  final window = ws.windowOfTab(Workspace.appViewTabId(session))!;
  final appView = SessionAppView.of(session)!;
  final height = content.height + (mac ? macChrome.chromeHeight : _captionHeight);
  shotSize(tester, Size(content.width, height));
  tester.view.display.size = const Size(1920, 1080);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: window.controls,
        child: mac
            ? Stack(
                children: [
                  WindowShell(
                    workspace: ws,
                    window: window,
                    tabBarPosition: TabBarPosition.top,
                    tabBuilder: (context, tab) => SessionPage(session: session, appView: true),
                  ),
                  const _TrafficLights(),
                ],
              )
            : Column(
                children: [
                  _Caption(title: title, icon: icon, dark: brightness == Brightness.dark),
                  Expanded(
                    child: WindowShell(
                      workspace: ws,
                      window: window,
                      tabBarPosition: TabBarPosition.top,
                      tabBuilder: (context, tab) => SessionPage(session: session, appView: true),
                    ),
                  ),
                ],
              ),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pump();
  await tester.pump();
  if (open) {
    unawaited(appView.open(app, controls: window.controls, title: l.appViewWindowTitle));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
  }
  return _Window(session, ws, window, appView);
}

/// The pointer rests in the middle of the top edge: the toolbar comes out.
Future<TestGesture> _revealToolbar(WidgetTester tester) async {
  final zone = tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone')));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(300, 300));
  addTearDown(mouse.removePointer);
  await mouse.moveTo(zone);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  return mouse;
}

/// A reminder came in: it is built, and then slides in.
Future<void> _settleNotice(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    Future<(_Mac, WorkspaceApp, Uint8List)> start(WidgetTester tester) async {
      final png = (await tester.runAsync(_chromeIcon))!;
      final app = WorkspaceApp(
        id: 2,
        name: 'Google Chrome',
        running: true,
        launchable: true,
        identifier: 'com.google.Chrome',
        iconPng: png,
      );
      final s = _Mac(locale, apps: [app]);
      addTearDown(s.close);
      return (s, app, png);
    }

    testWidgets('the window with the toolbar away, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      await saveShot(tester, 'window-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window with the toolbar out, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      await _revealToolbar(tester);
      await saveShot(tester, 'window-toolbar-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar in a narrow window, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(
        tester,
        s,
        locale: locale,
        brightness: brightness,
        icon: png,
        app: app,
        content: const Size(640, 360),
      );
      await _revealToolbar(tester);
      await saveShot(tester, 'window-narrow-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the light reminder, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      s.simulateAppViewNotice(
        AppViewNoticeKind.inputBlocked,
        appName: 'Google Chrome',
        owner: locale.languageCode == 'zh' ? '访达' : 'Finder',
      );
      await _settleNotice(tester);
      await saveShot(tester, 'notice-light-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the reminder about another app in front, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      s.simulateAppViewNotice(
        AppViewNoticeKind.foregroundChanged,
        appName: 'Google Chrome',
        owner: locale.languageCode == 'zh' ? '访达' : 'Finder',
      );
      await _settleNotice(tester);
      await saveShot(tester, 'notice-foreground-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the reminder about a system dialog, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      s.simulateAppViewNotice(
        AppViewNoticeKind.systemWindow,
        appName: 'Google Chrome',
        owner: 'SecurityAgent',
      );
      await _settleNotice(tester);
      await saveShot(tester, 'notice-system-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window while the other computer follows a new size, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(tester, s, locale: locale, brightness: brightness, icon: png, app: app);
      s.hold = Completer<void>();
      // The user drags the edge of the window: narrower and a little lower.
      shotSize(tester, const Size(760, 572 + 20));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      await saveShot(tester, 'window-resizing-$tag');
      s.hold!.complete();
      await tester.pump(const Duration(milliseconds: 100));
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window on macOS, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      await _pumpWindow(
        tester,
        s,
        locale: locale,
        brightness: brightness,
        icon: png,
        app: app,
        mac: true,
      );
      await saveShot(tester, 'window-mac-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the card while the app opens, $tag', (tester) async {
      final (s, app, png) = await start(tester);
      s.openGate = Completer<void>();
      final w = await _pumpWindow(
        tester,
        s,
        locale: locale,
        brightness: brightness,
        icon: png,
        app: app,
        open: false,
      );
      unawaited(
        w.appView.open(
          app,
          controls: w.window.controls,
          title: lookupAppLocalizations(locale).appViewWindowTitle,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'opening-$tag');
      s.openGate!.complete();
      await tester.pump(const Duration(milliseconds: 100));
      await _end(tester);
    }, skip: !canShoot);
  }
}
