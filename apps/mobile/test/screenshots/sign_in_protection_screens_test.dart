// Renders reference images of the sign-in protections on a phone: the image to read, the wait
// after too many attempts, the two-step reminder and the list of recent sign-ins. It only runs
// when KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/account/account_settings.dart';
import 'package:kubedesk_mobile/features/account/recent_logins_page.dart';
import 'package:kubedesk_mobile/features/account/sign_in_sheet.dart';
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

  /// Starts the app with [home] inside the picture's frame.
  Future<MockKubeDeskClient> start(
    WidgetTester tester,
    Widget Function(BuildContext) home, {
    required String? account,
    required LanguageSetting language,
    required ThemeSetting theme,
  }) async {
    final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
    final client = await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      settings: settings,
      account: account,
      devicePixelRatio: 2,
      size: const Size(390, 700),
    );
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

  /// The sign-in sheet drawn in place, over a scrim, the way the modal route shows it. Drawing
  /// it inline keeps the label font of the picture's theme on its buttons.
  Widget sheet(BuildContext context) {
    final t = context.kd;
    return Scaffold(
      backgroundColor: t.scrim,
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: t.surfaceRaised,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
          ),
          child: KdSheetBody(title: context.l10n.signInTitle, child: const SignInForm()),
        ),
      ),
    );
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
    await settle(tester);
  }

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    testWidgets('mobile sign-in image $look', (tester) async {
      await start(tester, sheet, account: null, language: language, theme: theme);
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'wrong');
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await submit(tester);
      }
      await _save(tester, 'mobile-sign-in-captcha-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('mobile sign-in wait $look', (tester) async {
      await start(tester, sheet, account: null, language: language, theme: theme);
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'wrong');
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await submit(tester);
      }
      for (var i = 0; i < 2; i++) {
        await tester.enterText(find.byKey(const ValueKey('sign-in-captcha')), 'K7A9M');
        await tester.pump();
        await submit(tester);
      }
      await tester.pump(const Duration(seconds: 17));
      await _save(tester, 'mobile-sign-in-wait-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('mobile two-step reminder $look', (tester) async {
      await start(
        tester,
        (_) => const Scaffold(
          body: SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: AccountSettingsSection(),
            ),
          ),
        ),
        account: MockAccounts.untrustedAdmin,
        language: language,
        theme: theme,
      );
      await _save(tester, 'mobile-two-step-reminder-$look');
    }, skip: !canShoot);

    testWidgets('mobile recent sign-ins $look', (tester) async {
      final client = await start(
        tester,
        (_) => const Scaffold(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
      );
      for (var i = 0; i < 3; i++) {
        await expectLater(
          client.account.signIn(username: 'alex', password: 'wrong'),
          throwsA(isA<KdError>()),
        );
      }
      await expectLater(
        client.account.signIn(username: 'alex', password: MockAccounts.password),
        throwsA(isA<KdError>()),
      );
      client.recordMockQrDecision(approved: true);
      client.recordMockQrDecision(approved: false);
      // Opened the way the settings do, so that the back button is there.
      unawaited(RecentLoginsPage.open(tester.element(find.byType(Scaffold).first)));
      await settle(tester);
      await _save(tester, 'mobile-recent-logins-$look');
    }, skip: !canShoot);
  }
}
