// Renders reference images of the remote app: the list of apps, the window with its
// toolbar, the reminders, the end cards, the display menu and the host panel, in
// Chinese light and dark and in English light. It only runs when KD_SHOT_DIR names a
// folder to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT,
// default: a macOS one).
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/host/_host_harness.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

/// The three ways each picture is taken.
const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

/// A small app icon, drawn here and encoded as a PNG, as the other computer sends them.
Future<Uint8List> _icon(Color top, Color bottom, void Function(ui.Canvas, double) glyph) async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final body = RRect.fromRectAndRadius(
    const Rect.fromLTWH(4, 4, size - 8, size - 8),
    const Radius.circular(30),
  );
  canvas.drawRRect(
    body,
    Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, size), [top, bottom]),
  );
  glyph(canvas, size);
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<List<WorkspaceApp>> _apps(bool chinese) async {
  final white = Paint()..color = Colors.white;
  final ring = Paint()
    ..color = Colors.white
    ..style = PaintingStyle.stroke
    ..strokeWidth = 9;
  final safari = await _icon(const Color(0xFF58B7FF), const Color(0xFF1B6BEA), (c, s) {
    c.drawCircle(Offset(s / 2, s / 2), 38, ring);
    final needle = Path()
      ..moveTo(s * 0.64, s * 0.34)
      ..lineTo(s * 0.54, s * 0.54)
      ..lineTo(s * 0.36, s * 0.66)
      ..lineTo(s * 0.46, s * 0.46)
      ..close();
    c.drawPath(needle, white);
  });
  final chrome = await _icon(const Color(0xFFF5F5F5), const Color(0xFFDADCE0), (c, s) {
    c.drawCircle(Offset(s / 2, s / 2), 40, Paint()..color = const Color(0xFFEA4335));
    c.drawArc(
      Rect.fromCircle(center: Offset(s / 2, s / 2), radius: 40),
      0.5,
      2.1,
      true,
      Paint()..color = const Color(0xFF34A853),
    );
    c.drawArc(
      Rect.fromCircle(center: Offset(s / 2, s / 2), radius: 40),
      2.6,
      2.1,
      true,
      Paint()..color = const Color(0xFFFBBC05),
    );
    c.drawCircle(Offset(s / 2, s / 2), 20, white);
    c.drawCircle(Offset(s / 2, s / 2), 14, Paint()..color = const Color(0xFF4285F4));
  });
  final wechat = await _icon(const Color(0xFF45D86B), const Color(0xFF12A94A), (c, s) {
    c.drawOval(Rect.fromCenter(center: Offset(s * 0.43, s * 0.45), width: 62, height: 52), white);
    c.drawOval(
      Rect.fromCenter(center: Offset(s * 0.62, s * 0.6), width: 52, height: 44),
      Paint()..color = const Color(0xFFE6F8EC),
    );
  });
  final notes = await _icon(const Color(0xFFFFE27A), const Color(0xFFF2B400), (c, s) {
    for (var i = 0; i < 4; i++) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.26, s * 0.3 + i * 17, s * 0.48, 7),
          const Radius.circular(3.5),
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.9),
      );
    }
  });
  final terminal = await _icon(const Color(0xFF3B3F47), const Color(0xFF14161A), (c, s) {
    final prompt = Path()
      ..moveTo(s * 0.28, s * 0.36)
      ..lineTo(s * 0.46, s * 0.5)
      ..lineTo(s * 0.28, s * 0.64);
    c.drawPath(
      prompt,
      ring
        ..color = const Color(0xFF7CF0A6)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(s * 0.52, s * 0.62, 28, 8),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFF7CF0A6),
    );
  });
  return [
    WorkspaceApp(
      id: 1,
      name: chinese ? 'Safari 浏览器' : 'Safari',
      running: true,
      launchable: true,
      identifier: 'com.apple.Safari',
      iconPng: safari,
    ),
    WorkspaceApp(
      id: 2,
      name: 'Google Chrome',
      running: true,
      launchable: true,
      identifier: 'com.google.Chrome',
      iconPng: chrome,
    ),
    WorkspaceApp(
      id: 3,
      name: chinese ? '微信' : 'WeChat',
      running: true,
      launchable: true,
      identifier: 'com.tencent.xinWeChat',
      iconPng: wechat,
    ),
    WorkspaceApp(
      id: 4,
      name: chinese ? '备忘录' : 'Notes',
      running: false,
      launchable: true,
      identifier: 'com.apple.Notes',
      iconPng: notes,
    ),
    WorkspaceApp(
      id: 5,
      name: chinese ? '终端' : 'Terminal',
      running: false,
      launchable: true,
      identifier: 'com.apple.Terminal',
      iconPng: terminal,
    ),
  ];
}

MockRemoteSession _mac(
  Locale locale,
  List<WorkspaceApp> apps, {
  MockAppViewOptions? options,
}) => MockRemoteSession(
  options: MockOptions.test(
    remoteVirtualDisplays: true,
    appView: options ?? MockAppViewOptions(apps: apps),
  ),
  sessionId: 'shot-app',
  peerId: '482 113 906',
  peerName: locale.languageCode == 'zh' ? '设计部的 MacBook' : "Design team's MacBook",
  peerPlatform: DevicePlatform.macos,
);

String _title(String name) => name;

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// The tab of the session, toolbar out.
Future<void> _pumpTab(
  WidgetTester tester,
  RemoteSession session,
  FakeWindowControls controls, {
  required Locale locale,
  required Brightness brightness,
}) async {
  shotSize(tester, const Size(1100, 720));
  tester.view.display.size = const Size(1920, 1080);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: controls,
        child: SessionPage(session: session),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await _settle(tester);
}

/// The window of the remote app, with the app on.
Future<SessionAppView> _pumpWindow(
  WidgetTester tester,
  MockRemoteSession session,
  FakeWindowControls controls, {
  required Locale locale,
  required Brightness brightness,
  WorkspaceApp? app,
  Size size = const Size(1000, 640),
}) async {
  shotSize(tester, size);
  tester.view.display.size = const Size(1920, 1080);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: controls,
        child: SessionPage(session: session, appView: true),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await _settle(tester);
  final appView = SessionAppView.of(session)!;
  final chosen = app ?? (await session.appViewAccess!.listAppViewApps())[1];
  unawaited(appView.open(chosen, controls: controls, title: _title));
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 50));
  await _settle(tester);
  return appView;
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    final zh = locale.languageCode == 'zh';

    testWidgets('the list of apps, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      final controls = FakeWindowControls();
      await _pumpTab(tester, s, controls, locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-entry')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-$tag');
    }, skip: !canShoot);

    testWidgets('the list of apps, searched, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpTab(tester, s, FakeWindowControls(), locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-entry')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('app-picker-search')), zh ? '备' : 'no');
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-search-$tag');
    }, skip: !canShoot);

    testWidgets('the window and its toolbar, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[1],
      );
      await saveShot(tester, 'toolbar-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the key mapping switched off, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[2],
      );
      await tester.tap(find.byKey(const ValueKey('app-view-key-mapping')));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'toolbar-mapping-off-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the reminder about a system dialog, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[1],
      );
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'SecurityAgent');
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'notice-system-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the reminder about another app in front, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[1],
      );
      s.simulateAppViewNotice(AppViewNoticeKind.foregroundChanged, appName: zh ? '访达' : 'Finder');
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'notice-foreground-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the light reminder about a click outside the app, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[1],
      );
      s.simulateAppViewNotice(AppViewNoticeKind.inputBlocked);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'notice-light-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the app quit, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpWindow(
        tester,
        s,
        FakeWindowControls(),
        locale: locale,
        brightness: brightness,
        app: apps[1],
      );
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'ended-$tag');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the app opening, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _SlowMac(
        locale,
        apps,
      );
      addTearDown(s.close);
      final controls = FakeWindowControls();
      shotSize(tester, const Size(1000, 640));
      tester.view.display.size = const Size(1920, 1080);
      await tester.pumpWidget(
        shotApp(
          WindowScope(
            controls: controls,
            child: SessionPage(session: s, appView: true),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      SessionViewState.of(s).toolbarPinned = true;
      await _settle(tester);
      unawaited(SessionAppView.of(s)!.open(apps[1], controls: controls, title: _title));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await saveShot(tester, 'opening-$tag');
      s.gate.complete();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the display menu with the remote app, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(locale, apps);
      addTearDown(s.close);
      await _pumpTab(tester, s, FakeWindowControls(), locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await saveShot(tester, 'menu-$tag');
    }, skip: !canShoot);

    testWidgets('the display menu where it is not allowed, $tag', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'shot-app',
        peerId: '482 113 906',
        peerName: zh ? '设计部的 MacBook' : "Design team's MacBook",
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(s.close);
      await _pumpTab(tester, s, FakeWindowControls(), locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await saveShot(tester, 'menu-unavailable-$tag');
    }, skip: !canShoot);

    testWidgets('the display menu where somebody else has it, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(
        locale,
        apps,
        options: MockAppViewOptions(apps: apps, occupantName: zh ? '林小雨' : 'Mia Lin'),
      );
      addTearDown(s.close);
      await _pumpTab(tester, s, FakeWindowControls(), locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await saveShot(tester, 'menu-occupied-$tag');
    }, skip: !canShoot);

    testWidgets('the list of apps for taking over, $tag', (tester) async {
      final apps = (await tester.runAsync(() => _apps(zh)))!;
      final s = _mac(
        locale,
        apps,
        options: MockAppViewOptions(apps: apps, occupantName: zh ? '林小雨' : 'Mia Lin'),
      );
      addTearDown(s.close);
      await _pumpTab(tester, s, FakeWindowControls(), locale: locale, brightness: brightness);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-takeover')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-takeover-$tag');
    }, skip: !canShoot);

    testWidgets('the host panel, $tag', (tester) async {
      final env = await HostEnv.create(tester);
      final c = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(locale),
        topLeftFor: (size) => const Offset(900, 60),
      )..start();
      addTearDown(c.dispose);
      final info = env.client.simulateHostSession(controllerName: zh ? '陈晓' : 'Alex Chen');
      env.client.simulateHostAppView(
        info.sessionId,
        const AppViewDisplay(
          id: 3,
          width: 1456,
          height: 940,
          hiDpi: true,
          appName: 'Google Chrome',
        ),
      );
      await tester.pump();
      await tester.pump();
      shotSize(tester, Size(420, c.size.height));
      await tester.pumpWidget(
        shotApp(
          HostPanelPage(controller: c),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'host-panel-slim-$tag');
      c.toggleCollapsed();
      shotSize(tester, Size(420, c.size.height));
      await tester.pumpWidget(
        shotApp(
          HostPanelPage(controller: c),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'host-panel-$tag');
    }, skip: !canShoot);
  }
}

/// A Mac whose start of a remote app waits for the test.
class _SlowMac extends MockRemoteSession {
  _SlowMac(Locale locale, List<WorkspaceApp> apps)
    : super(
        options: MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(apps: apps),
        ),
        sessionId: 'shot-slow',
        peerId: '482 113 906',
        peerName: locale.languageCode == 'zh' ? '设计部的 MacBook' : "Design team's MacBook",
        peerPlatform: DevicePlatform.macos,
      );

  final Completer<void> gate = Completer<void>();

  @override
  Future<AppViewDisplay> startAppView(int appId, MatchWindowSize size) async {
    await gate.future;
    return super.startAppView(appId, size);
  }
}
