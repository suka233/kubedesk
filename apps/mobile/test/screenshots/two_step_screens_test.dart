// Renders reference images of turning two-step verification on and off on a phone: the key and the
// code to enter, the prompt to sign in again, the refusal for an administrator who is outside the
// allowed networks, and the sheet that turns it off. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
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
import 'package:kubedesk_mobile/features/account/two_step_disable_sheet.dart';
import 'package:kubedesk_mobile/features/account/two_step_setup_page.dart';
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

/// A server that does not let an administrator start two-step setup from this session.
class _SetupRefused extends MockKubeDeskClient {
  _SetupRefused(MockOptions options) : super(options: options);

  @override
  Future<AccountTotpSetup> totpSetup() async =>
      throw const KdError('two_step_setup_untrusted', 'not allowed from here');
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
    MockKubeDeskClient Function(MockOptions options)? createClient,
  }) async {
    final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
    final client = await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      settings: settings,
      account: account,
      devicePixelRatio: 2,
      size: const Size(390, 700),
      createClient: createClient,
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

  /// The disable sheet drawn in place over a scrim, the way the modal route shows it.
  Widget disableSheet(BuildContext context) {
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
          child: KdSheetBody(
            title: context.l10n.twoStepDisableTitle,
            child: const TwoStepDisableForm(),
          ),
        ),
      ),
    );
  }

  /// Opens the setup page the way the settings do, with the buttons in a font that has the glyphs.
  Future<void> openSetup(WidgetTester tester) async {
    final context = tester.element(find.byType(Scaffold).first);
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (ctx) =>
              Theme(data: _withLabelFont(Theme.of(ctx)), child: const TwoStepSetupPage()),
        ),
      ),
    );
    await settle(tester);
  }

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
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

    testWidgets('mobile two-step setup $look', (tester) async {
      await start(
        tester,
        (_) => const Scaffold(),
        account: MockAccounts.untrustedAdmin,
        language: language,
        theme: theme,
      );
      await openSetup(tester);
      await _save(tester, 'mobile-two-step-setup-$look');
    }, skip: !canShoot);

    testWidgets('mobile two-step setup code $look', (tester) async {
      await start(
        tester,
        (_) => const Scaffold(),
        account: MockAccounts.untrustedAdmin,
        language: language,
        theme: theme,
      );
      await openSetup(tester);
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -2000));
      await settle(tester);
      await _save(tester, 'mobile-two-step-code-$look');
    }, skip: !canShoot);

    testWidgets('mobile two-step done $look', (tester) async {
      await start(
        tester,
        (_) => const Scaffold(),
        account: MockAccounts.untrustedAdmin,
        language: language,
        theme: theme,
      );
      await openSetup(tester);
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('two-step-confirm')));
      await settle(tester);
      await _save(tester, 'mobile-two-step-done-$look');
    }, skip: !canShoot);

    testWidgets('mobile two-step refused $look', (tester) async {
      await start(
        tester,
        (_) => const Scaffold(),
        account: MockAccounts.untrustedAdmin,
        language: language,
        theme: theme,
        createClient: _SetupRefused.new,
      );
      await openSetup(tester);
      await _save(tester, 'mobile-two-step-refused-$look');
    }, skip: !canShoot);

    testWidgets('mobile two-step disable $look', (tester) async {
      await start(
        tester,
        disableSheet,
        account: MockAccounts.admin,
        language: language,
        theme: theme,
      );
      await _save(tester, 'mobile-two-step-disable-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
