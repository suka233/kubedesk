// Renders reference images of the connection errors shown for a Linux computer that refuses a
// connection for a reason in its desktop (the sign-in screen, a text console, no desktop, a desktop
// that is still getting ready, a lock screen nobody can confirm from). It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/connect/connect_errors.dart';
import 'package:kubedesk_mobile/features/connect/connect_sheets.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../features/connect/settle.dart';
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
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  const reasons = [
    ('wayland-sign-in', KdErrorCode.linuxWaylandSignIn),
    ('text-console', KdErrorCode.linuxTextConsole),
    ('no-graphical-session', KdErrorCode.linuxNoGraphicalSession),
    ('desktop-helper-pending', KdErrorCode.linuxDesktopHelperPending),
    ('confirmation-unavailable', KdErrorCode.linuxDesktopConfirmationUnavailable),
  ];

  for (final (look, language, theme) in looks) {
    for (final (name, code) in reasons) {
      testWidgets('mobile Linux connect error $name $look', (tester) async {
        final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
        await pumpMobileApp(
          tester,
          const SizedBox.shrink(),
          settings: settings,
          devicePixelRatio: 2,
          size: const Size(390, 700),
        );
        // The sheet drawn in place, over a scrim, the way the modal route shows it. Drawing it
        // inline keeps the label font of the picture's theme on its buttons.
        await tester.pumpWidget(
          RepaintBoundary(
            key: _boundary,
            child: KdApp(
              home: Builder(
                builder: (context) => Theme(
                  data: _withLabelFont(Theme.of(context)),
                  child: Builder(
                    builder: (context) {
                      final t = context.kd;
                      return Scaffold(
                        backgroundColor: t.scrim,
                        body: Align(
                          alignment: Alignment.bottomCenter,
                          child: Material(
                            color: t.surfaceRaised,
                            shape: const RoundedRectangleBorder(
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(KdTokens.rDialog),
                              ),
                            ),
                            child: ConnectErrorSheet(
                              info: describeConnectError(
                                context.l10n,
                                KdError(code),
                                peerId: 'a40552016',
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await settle(tester);
        await _save(tester, 'mobile-linux-connect-error-$name-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }
  }
}
