// Renders reference images of the server check of the first-run page on a phone when the server
// uses a self-signed certificate: the first use with its notice, and a server that was trusted
// before. It only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font
// with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../support/harness.dart';

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  // Pictures are decoded off the frame loop; give them a moment, then draw again.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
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

/// The buttons of the app theme carry a label style without a font family, which the test engine
/// draws with a font that has no Chinese glyphs. Give them the text theme's resolved family.
ThemeData _withLabelFont(ThemeData theme) {
  ButtonStyle fixed(ButtonStyle? style) => (style ?? const ButtonStyle()).copyWith(
    textStyle: WidgetStatePropertyAll(theme.textTheme.labelLarge),
  );
  return theme.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: fixed(theme.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: fixed(theme.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: fixed(theme.textButtonTheme.style)),
  );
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
      'Menlo',
      'SF Mono',
      'Roboto Mono',
    ]) {
      final font = FontLoader(family)..addFont(Future.value(bytes));
      await font.load();
    }
    final root = Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter';
    final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  // Light in Chinese, dark in English, so that both languages and both themes are seen.
  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    for (final (state, trustedBefore) in [('first-use', false), ('trusted', true)]) {
      testWidgets('mobile self-signed $state $look', (tester) async {
        final client = await pumpMobileApp(
          tester,
          const SizedBox.shrink(),
          settings: AppSettings(language: language, theme: theme),
          devicePixelRatio: 2,
          size: const Size(390, 844),
          createClient: (o) => MockKubeDeskClient(
            options: MockOptions.test(
              platform: o.platform,
              initialSettings: o.initialSettings,
              initialAccount: o.initialAccount,
              selfSignedTls: true,
            ),
          ),
        );
        if (trustedBefore) {
          final probe = await client.probeServer('192.0.2.10');
          await client.trustServer(probe.address, probe.fingerprint);
        }
        await tester.pumpWidget(
          RepaintBoundary(
            key: _boundary,
            child: KdApp(
              home: Builder(
                builder: (context) => Theme(
                  data: _withLabelFont(Theme.of(context)),
                  child: OnboardingPage(onSkip: () {}),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '192.0.2.10');
        await tester.pump();
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();
        await _save(tester, 'mobile-$state-self-signed-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }
  }
}
