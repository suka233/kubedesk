// Shared by the screenshot tests of the phone app: the font with Chinese glyphs, the frame the
// picture is cut from, and the writing of the PNG. The tests that use it only run when
// KD_SHOT_DIR names a folder to write to and a system font with Chinese glyphs exists
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../features/account/_account_harness.dart';
import '../support/harness.dart';

final shotDir = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// Whether this run was asked for pictures, and can draw them.
bool get canShoot => shotDir != null && File(_fontPath).existsSync();

/// Lends the test engine a font with Chinese glyphs, and the real icon font.
Future<void> loadShotFonts() async {
  if (!canShoot) return;
  final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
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
}

/// The buttons of the app theme carry a label style without a font family, which the test engine
/// draws with a font that has no Chinese glyphs. Give them the text theme's resolved family.
ThemeData _withLabelFont(ThemeData theme) {
  final family = theme.textTheme.labelLarge?.fontFamily;
  ButtonStyle fixed(ButtonStyle? style) => (style ?? const ButtonStyle()).copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => (style?.textStyle?.resolve(states) ?? theme.textTheme.labelLarge)?.copyWith(
        fontFamily: family,
      ),
    ),
  );
  return theme.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: fixed(theme.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: fixed(theme.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: fixed(theme.textButtonTheme.style)),
  );
}

/// Starts the app (a spy client, so that the test can script it) with [home] inside the frame of
/// the picture. [size] is the window in logical pixels; the picture is drawn twice as sharp.
Future<AccountSpyClient> startShot(
  WidgetTester tester,
  Widget Function(BuildContext) home, {
  required String? account,
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = const Size(390, 760),
  void Function(AccountSpyClient client)? setup,
}) async {
  final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
  final client =
      await pumpMobileApp(
            tester,
            const SizedBox.shrink(),
            settings: settings,
            account: account,
            devicePixelRatio: 2,
            size: size,
            createClient: (options) {
              final client = AccountSpyClient(options: options);
              setup?.call(client);
              return client;
            },
          )
          as AccountSpyClient;
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: KdApp(
        home: Builder(
          builder: (context) =>
              Theme(data: _withLabelFont(Theme.of(context)), child: home(context)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return client;
}

/// Writes the frame as `$shotDir/[name].png`.
Future<void> saveShot(WidgetTester tester, String name) async {
  await tester.pump();
  // Pictures are decoded off the frame loop; give them a moment, then draw again.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$shotDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}
