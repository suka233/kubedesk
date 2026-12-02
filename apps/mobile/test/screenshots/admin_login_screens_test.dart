// Renders reference images of the administrator sign-in confirmation: the sheet, the second
// question and the explanation for an account that may not approve (in the sheet itself, and in
// the sheet that stands in when the code could not be read). It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_support.dart';
import 'package:kubedesk_mobile/features/scan/admin_block.dart';
import 'package:kubedesk_mobile/features/scan/scan_results.dart';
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

QrWebLogin _login() => QrWebLogin(
  requestId: 'shot-1',
  serverAddress: 'https://kubedesk.example.com',
  clientLabel: 'Web browser',
  expiresAt: DateTime.now().add(const Duration(seconds: 104)),
  isAdmin: true,
  clientIp: '203.0.113.42',
  userAgent:
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/126.0.0.0 Safari/537.36',
);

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

  /// Opens the sheet over a quiet page and saves the picture. [confirm] also taps Approve, to
  /// show the second question. [twoStepOn] gives the account two-step verification without
  /// signing it in again. [blocked] opens the explanation that stands in when the server refuses
  /// to show the code at all.
  Future<void> shoot(
    WidgetTester tester, {
    required String name,
    required String account,
    required LanguageSetting language,
    required ThemeSetting theme,
    bool confirm = false,
    bool twoStepOn = false,
    bool blocked = false,
    Size size = kPhone,
    double textScale = 1,
  }) async {
    final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
    final client = await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      settings: settings,
      account: account,
      devicePixelRatio: 2,
      size: size,
      textScale: textScale,
    );
    if (twoStepOn) await turnOnTwoStepKeepingSession(client);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: KdApp(
          home: Builder(
            builder: (context) => Theme(
              data: _withLabelFont(Theme.of(context)),
              child: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => blocked
                          ? showAdminBlocked(
                              context,
                              adminBlockFor(accountServiceOrNull()?.currentUser, refused: true)!,
                            )
                          : showLoginConfirm(context, _login()),
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    if (confirm) {
      await tester.tap(find.byType(FilledButton).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }
    await _save(tester, name);
  }

  // name, account, language, theme, confirm, twoStepOn, blocked
  const cases = [
    (
      'admin-confirm-light-zh',
      MockAccounts.admin,
      LanguageSetting.zh,
      ThemeSetting.light,
      false,
      false,
      false,
    ),
    (
      'admin-confirm-dark-en',
      MockAccounts.admin,
      LanguageSetting.en,
      ThemeSetting.dark,
      false,
      false,
      false,
    ),
    (
      'admin-confirm-second-question-light-zh',
      MockAccounts.admin,
      LanguageSetting.zh,
      ThemeSetting.light,
      true,
      false,
      false,
    ),
    (
      'admin-needs-two-step-light-zh',
      MockAccounts.untrustedAdmin,
      LanguageSetting.zh,
      ThemeSetting.light,
      false,
      false,
      true,
    ),
    (
      'admin-needs-two-step-dark-en',
      MockAccounts.untrustedAdmin,
      LanguageSetting.en,
      ThemeSetting.dark,
      false,
      false,
      true,
    ),
    (
      'admin-needs-code-light-zh',
      MockAccounts.untrustedAdmin,
      LanguageSetting.zh,
      ThemeSetting.light,
      false,
      true,
      true,
    ),
    (
      'admin-needs-code-dark-en',
      MockAccounts.untrustedAdmin,
      LanguageSetting.en,
      ThemeSetting.dark,
      false,
      true,
      true,
    ),
    (
      'admin-confirm-needs-two-step-light-zh',
      MockAccounts.untrustedAdmin,
      LanguageSetting.zh,
      ThemeSetting.light,
      false,
      false,
      false,
    ),
    (
      'admin-confirm-needs-code-dark-en',
      MockAccounts.untrustedAdmin,
      LanguageSetting.en,
      ThemeSetting.dark,
      false,
      true,
      false,
    ),
    (
      'admin-not-admin-dark-zh',
      MockAccounts.plain,
      LanguageSetting.zh,
      ThemeSetting.dark,
      false,
      false,
      false,
    ),
  ];
  for (final (name, account, language, theme, confirm, twoStepOn, blocked) in cases) {
    testWidgets('mobile $name', (tester) async {
      await shoot(
        tester,
        name: 'mobile-$name',
        account: account,
        language: language,
        theme: theme,
        confirm: confirm,
        twoStepOn: twoStepOn,
        blocked: blocked,
      );
      // Leave no countdown timer behind.
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }

  testWidgets('mobile admin-needs-two-step-small-large-text-light-zh', (tester) async {
    await shoot(
      tester,
      name: 'mobile-admin-needs-two-step-small-large-text-light-zh',
      account: MockAccounts.untrustedAdmin,
      language: LanguageSetting.zh,
      theme: ThemeSetting.light,
      blocked: true,
      size: kSmallPhone,
      textScale: 1.3,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !canShoot);
}
