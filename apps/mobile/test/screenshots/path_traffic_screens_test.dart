// Renders reference images of the connection details sheet on a phone: the kind
// of path, the sentence about it and the traffic of the session. It only runs
// when KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/harness.dart';

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shot/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// The mock session with the traffic of one that has been running for a while:
/// the mock itself only starts counting.
class _BusySession extends MockRemoteSession {
  _BusySession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: '设计部的 MacBook',
      );

  SessionStats _grown(SessionStats s) => SessionStats(
    fps: 60,
    bitrateKbps: s.bitrateKbps,
    rttMs: s.rttMs,
    path: s.path,
    directRoute: s.directRoute,
    bytesSent: s.bytesSent + 12897484,
    bytesReceived: s.bytesReceived + 1331439862,
    codec: s.codec,
    decodeMs: s.decodeMs,
  );

  @override
  SessionStats get currentStats => _grown(super.currentStats);

  @override
  Stream<SessionStats> get stats => super.stats.map(_grown);
}

enum _Path { lan, overlay, relay }

void main() {
  final canShoot = _shot != null && File(_fontPath).existsSync();

  setUpAll(() async {
    if (!canShoot) return;
    final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
    // The app theme asks for the platform fonts; lend them a font that has
    // Chinese glyphs so the text in the image can be read.
    for (final family in [
      'Roboto',
      'FlutterTest',
      '.AppleSystemUIFont',
      '.SF UI Text',
      '.SF Pro Text',
      'Menlo',
      'SF Mono',
      'Roboto Mono',
    ]) {
      final font = FontLoader(family)..addFont(Future.value(bytes));
      await font.load();
    }
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  for (final (path, language, theme, name) in const [
    (_Path.overlay, LanguageSetting.zh, ThemeSetting.light, 'mobile-info-overlay-light-zh'),
    (_Path.lan, LanguageSetting.zh, ThemeSetting.light, 'mobile-info-lan-light-zh'),
    (_Path.relay, LanguageSetting.zh, ThemeSetting.light, 'mobile-info-relay-light-zh'),
    (_Path.overlay, LanguageSetting.en, ThemeSetting.dark, 'mobile-info-overlay-dark-en'),
  ]) {
    testWidgets('connection details ($name)', (tester) async {
      final prefs = MobilePrefs();
      await prefs.setTouchMode(TouchMode.touchpad);
      resetSessionCoach();
      final session = _BusySession();
      addTearDown(session.close);
      switch (path) {
        case _Path.lan:
          break;
        case _Path.overlay:
          session.simulateStatsOverlay();
        case _Path.relay:
          session.simulateStatsDegrade(webSocket: false);
      }
      await pumpMobileApp(
        tester,
        const SizedBox.shrink(),
        prefs: prefs,
        settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
        devicePixelRatio: 2,
        size: const Size(390, 844),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: _boundary,
          child: KdApp(home: SessionPage(session: session)),
        ),
      );
      await tester.pumpAndSettle();
      final gotIt = find.text(language == LanguageSetting.zh ? '知道了' : 'Got it');
      if (gotIt.evaluate().isNotEmpty) {
        await tester.tap(gotIt);
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
      await tester.pumpAndSettle();
      final info = find.text(language == LanguageSetting.zh ? '连接详情' : 'Connection details');
      await tester.dragUntilVisible(
        info,
        find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first,
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      await tester.tap(info);
      await tester.pumpAndSettle();
      await _save(tester, name);
    }, skip: !canShoot);
  }
}
