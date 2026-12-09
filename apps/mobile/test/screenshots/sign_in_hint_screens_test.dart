// Renders reference images of how the phone tells people that signing in is optional: the home
// page signed out and signed in, and the note under the sign-in form. Only runs when KD_SHOT_DIR
// names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/account/account_settings.dart';
import 'package:kubedesk_mobile/features/account/sign_in_sheet.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '_shot_support.dart';

/// The sheet drawn in place over [behind], under a scrim, the way the modal route shows it.
/// Drawing it inline keeps the label font of the picture's theme on its buttons.
Widget _sheet(BuildContext context, {required Widget behind}) {
  final t = context.kd;
  return Stack(
    children: [
      Positioned.fill(child: behind),
      Positioned.fill(child: ColoredBox(color: t.scrim)),
      Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: t.surfaceRaised,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
          ),
          child: KdSheetBody(title: context.l10n.signInTitle, child: const SignInForm()),
        ),
      ),
    ],
  );
}

void main() {
  setUpAll(loadShotFonts);

  const looks = [
    ('zh-light', LanguageSetting.zh, ThemeSetting.light),
    ('zh-dark', LanguageSetting.zh, ThemeSetting.dark),
    ('en-light', LanguageSetting.en, ThemeSetting.light),
    ('en-dark', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    testWidgets('home signed out $look', (tester) async {
      await startShot(
        tester,
        (_) => const HomePage(),
        account: null,
        language: language,
        theme: theme,
        size: const Size(390, 844),
      );
      await saveShot(tester, 'home-signed-out-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('home signed out, small phone $look', (tester) async {
      await startShot(
        tester,
        (_) => const HomePage(),
        account: null,
        language: language,
        theme: theme,
        size: const Size(320, 640),
      );
      await saveShot(tester, 'home-signed-out-small-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('home signed in $look', (tester) async {
      await startShot(
        tester,
        (_) => const HomePage(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 844),
      );
      await saveShot(tester, 'home-signed-in-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('sign-in sheet note $look', (tester) async {
      await startShot(
        tester,
        (context) => Scaffold(body: _sheet(context, behind: const HomePage())),
        account: null,
        language: language,
        theme: theme,
        size: const Size(390, 760),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'sign-in-note-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('settings account row signed out $look', (tester) async {
      await startShot(
        tester,
        (_) => const Scaffold(
          body: SafeArea(
            child: Padding(padding: EdgeInsets.all(16), child: AccountSettingsSection()),
          ),
        ),
        account: null,
        language: language,
        theme: theme,
        size: const Size(390, 280),
      );
      await saveShot(tester, 'settings-account-signed-out-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
