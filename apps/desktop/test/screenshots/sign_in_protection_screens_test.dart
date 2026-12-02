// Renders reference images of the sign-in protections on the desktop: the image to read, the
// wait after too many attempts, the two-step reminder and the list of recent sign-ins. It only
// runs when KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese
// glyphs (KD_SHOT_FONT, default: a macOS one).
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
import 'package:kubedesk_desktop/features/account/account_settings.dart';
import 'package:kubedesk_desktop/features/account/recent_logins_dialog.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/account/_account_harness.dart';
import '../features/onboarding/_harness.dart' show setTestSize;

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// The theme of the app, with a font that has Chinese glyphs, so that the text in the image can
/// be read (tests draw with a box font otherwise).
ThemeData _theme(Brightness brightness) {
  final base = brightness == Brightness.dark ? KdTheme.dark() : KdTheme.light();
  ButtonStyle? withFont(ButtonStyle? style) => style?.copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => style.textStyle?.resolve(states)?.copyWith(fontFamily: 'KdShot'),
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'KdShot'),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'KdShot'),
    filledButtonTheme: FilledButtonThemeData(style: withFont(base.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: withFont(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: withFont(base.textButtonTheme.style)),
  );
}

Widget _app(Widget child, {required Brightness brightness, required Locale locale}) =>
    RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(brightness),
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: child),
      ),
    );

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

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

void main() {
  final canShoot = _shot != null && File(_fontPath).existsSync();

  setUpAll(() async {
    if (!canShoot) return;
    final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
    for (final family in ['KdShot', 'Menlo', 'SF Mono', 'Roboto Mono']) {
      final font = FontLoader(family)..addFont(Future.value(bytes));
      await font.load();
    }
    // Tests draw icons with a box font unless the real one is loaded.
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  setUp(HomeNavigation.reset);

  const looks = [
    ('light-zh', Brightness.light, Locale('zh')),
    ('dark-en', Brightness.dark, Locale('en')),
  ];

  Future<AccountEnv> openSignIn(
    WidgetTester tester,
    Brightness brightness,
    Locale locale,
  ) async {
    final env = await AccountEnv.create(tester, signedIn: false);
    setTestSize(tester, const Size(900, 720));
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1800, 1440);
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showSignInDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return env;
  }

  Future<void> reachImage(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'wrong');
      await tester.pump();
      await tester.tap(find.byType(FilledButton).last);
      await _settle(tester);
    }
  }

  for (final (look, brightness, locale) in looks) {
    testWidgets('desktop sign-in image $look', (tester) async {
      await openSignIn(tester, brightness, locale);
      await reachImage(tester);
      await _save(tester, 'desktop-sign-in-captcha-$look');
    }, skip: !canShoot);

    testWidgets('desktop sign-in wait $look', (tester) async {
      await openSignIn(tester, brightness, locale);
      await reachImage(tester);
      for (var i = 0; i < 2; i++) {
        await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
        await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'wrong');
        await tester.enterText(find.byKey(const ValueKey('sign-in-captcha')), 'K7A9M');
        await tester.pump();
        await tester.tap(find.byType(FilledButton).last);
        await _settle(tester);
      }
      await tester.pump(const Duration(seconds: 17));
      await _save(tester, 'desktop-sign-in-wait-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('desktop two-step reminder $look', (tester) async {
      final env = await AccountEnv.create(tester);
      env.client.signedInAccount = MockAccounts.untrustedAdmin;
      setTestSize(tester, const Size(900, 560));
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1800, 1120);
      await tester.pumpWidget(
        _app(
          const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: AccountSettingsSection(),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await _save(tester, 'desktop-two-step-reminder-$look');
    }, skip: !canShoot);

    testWidgets('desktop recent sign-ins $look', (tester) async {
      final env = await AccountEnv.create(tester);
      for (var i = 0; i < 3; i++) {
        await expectLater(
          env.client.signIn(username: 'alex', password: 'wrong'),
          throwsA(isA<KdError>()),
        );
      }
      await expectLater(
        env.client.signIn(username: 'alex', password: MockAccounts.password),
        throwsA(isA<KdError>()),
      );
      env.client.recordMockQrDecision(approved: true);
      env.client.recordMockQrDecision(approved: false);
      setTestSize(tester, const Size(900, 720));
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1800, 1440);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => unawaited(showRecentLoginsDialog(context)),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await _save(tester, 'desktop-recent-logins-$look');
    }, skip: !canShoot);
  }
}
