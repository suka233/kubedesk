// Renders reference images of turning two-step verification on and off on the desktop: the reminder
// in the account settings, the key and the code to enter, the prompt to sign in again, and the
// dialog that turns it off. It only runs when KD_SHOT_DIR names a folder to write them to, and
// needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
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

  /// The account settings in a window of [size] logical pixels, drawn at twice the density.
  Future<AccountEnv> openSettings(
    WidgetTester tester,
    String account,
    Brightness brightness,
    Locale locale, {
    Size size = const Size(900, 780),
  }) async {
    final env = await AccountEnv.create(tester);
    env.client.signedInAccount = account;
    setTestSize(tester, size);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = size * 2;
    await tester.pumpWidget(
      _app(
        const SingleChildScrollView(padding: EdgeInsets.all(24), child: AccountSettingsSection()),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.pumpAndSettle();
    return env;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await _settle(tester);
  }

  for (final (look, brightness, locale) in looks) {
    testWidgets('desktop two-step reminder $look', (tester) async {
      await openSettings(
        tester,
        MockAccounts.untrustedAdmin,
        brightness,
        locale,
        size: const Size(900, 600),
      );
      await _save(tester, 'desktop-two-step-reminder-$look');
    }, skip: !canShoot);

    testWidgets('desktop two-step setup $look', (tester) async {
      await openSettings(tester, MockAccounts.untrustedAdmin, brightness, locale);
      await tapKey(tester, 'two-step-start');
      await _save(tester, 'desktop-two-step-setup-$look');
    }, skip: !canShoot);

    testWidgets('desktop two-step refused outside the allowed networks $look', (tester) async {
      final env = await openSettings(tester, MockAccounts.untrustedAdmin, brightness, locale);
      env.client.failNext('totpSetup', const KdError('two_step_setup_untrusted'));
      await tapKey(tester, 'two-step-start');
      await _save(tester, 'desktop-two-step-refused-$look');
    }, skip: !canShoot);

    testWidgets('desktop two-step wrong code $look', (tester) async {
      await openSettings(tester, MockAccounts.untrustedAdmin, brightness, locale);
      await tapKey(tester, 'two-step-start');
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), '000000');
      await tester.pump();
      await tapKey(tester, 'two-step-confirm');
      await _save(tester, 'desktop-two-step-wrong-code-$look');
    }, skip: !canShoot);

    testWidgets('desktop two-step done $look', (tester) async {
      await openSettings(tester, MockAccounts.untrustedAdmin, brightness, locale);
      await tapKey(tester, 'two-step-start');
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tapKey(tester, 'two-step-confirm');
      await _save(tester, 'desktop-two-step-done-$look');
    }, skip: !canShoot);

    testWidgets('desktop two-step disable $look', (tester) async {
      await openSettings(tester, MockAccounts.admin, brightness, locale);
      await tapKey(tester, 'two-step-disable');
      await _save(tester, 'desktop-two-step-disable-$look');
    }, skip: !canShoot);
  }
}
