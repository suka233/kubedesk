// Renders reference images of the brand mark on the phone home page and the
// welcome page. It only runs when KD_SHOT_DIR names a folder to write them to,
// and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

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

  Future<void> shoot(WidgetTester tester, Widget home, AppSettings settings, String name) async {
    await pumpMobileApp(tester, home, settings: settings, devicePixelRatio: 2);
    // Wrap the app in a boundary that the picture is taken from.
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: KdApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
    await _save(tester, name);
  }

  testWidgets('home page', (tester) async {
    await shoot(
      tester,
      const HomePage(),
      const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      'mobile-light-zh-home',
    );
  }, skip: !canShoot);

  testWidgets('welcome page', (tester) async {
    await shoot(
      tester,
      const HomeGate(),
      const AppSettings(language: LanguageSetting.zh),
      'mobile-light-zh-welcome',
    );
  }, skip: !canShoot);
}
