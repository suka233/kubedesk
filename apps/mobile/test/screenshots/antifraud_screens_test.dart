// Renders reference images of the scam reminders on a phone (the switch, the reminder under the
// accept mode, the reminder in the fixed-password sheet) and of the two server refusals (the
// connection error and the registration error). It only runs when KD_SHOT_DIR names a folder to
// write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/connect/connect_errors.dart';
import 'package:kubedesk_mobile/features/connect/connect_sheets.dart';
import 'package:kubedesk_mobile/features/home/server_error_detail.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '../features/connect/settle.dart';
import '_shot_support.dart';

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

const _phone = Size(390, 844);

/// Scrolls so that [target] sits [alignment] of the way down the screen. The page builds only the
/// rows near the screen, so it is first scrolled until the row exists.
Future<void> _scrollTo(WidgetTester tester, Finder target, double alignment) async {
  await tester.scrollUntilVisible(target, 300, scrollable: find.byType(Scrollable).first);
  // Not awaited: the scroll is an animation that only the test's own pumping advances.
  unawaited(
    Scrollable.ensureVisible(
      tester.element(target),
      alignment: alignment,
      duration: const Duration(milliseconds: 10),
    ),
  );
  await tester.pumpAndSettle();
}

/// A sheet drawn in place, over a scrim, the way the modal route shows it. Drawing it inline keeps
/// the label font of the picture's theme on its buttons.
Widget _sheet(BuildContext context, Widget child) {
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
        child: child,
      ),
    ),
  );
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, language, theme) in _looks) {
    testWidgets('mobile settings: the reminder under the accept mode ($look)', (tester) async {
      await startShot(
        tester,
        (_) => const SettingsPage(),
        account: null,
        language: language,
        theme: theme,
        size: _phone,
      );
      await _scrollTo(tester, find.byKey(const ValueKey('settings-accept-mode')), 0.5);
      await tester.tap(find.byKey(const ValueKey('settings-accept-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accept-mode-passwordDirect')));
      await tester.pumpAndSettle();
      await _scrollTo(tester, find.byKey(const ValueKey('settings-fraud-note-accept')), 0.5);
      await saveShot(tester, 'mobile-settings-accept-note-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('mobile settings: the switch ($look)', (tester) async {
      await startShot(
        tester,
        (_) => const SettingsPage(),
        account: null,
        language: language,
        theme: theme,
        size: _phone,
      );
      await _scrollTo(tester, find.byKey(const ValueKey('settings-fraud-warnings')), 0.3);
      await saveShot(tester, 'mobile-settings-fraud-switch-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('mobile settings: the fixed-password sheet ($look)', (tester) async {
      await startShot(
        tester,
        (_) => const SettingsPage(),
        account: null,
        language: language,
        theme: theme,
        size: _phone,
      );
      await _scrollTo(tester, find.byKey(const ValueKey('settings-fixed-password')), 0.5);
      await tester.tap(find.byKey(const ValueKey('settings-fixed-password')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-fixed-password-note-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    for (final code in [KdErrorCode.blocked, KdErrorCode.rateLimited]) {
      testWidgets('mobile connection error $code ($look)', (tester) async {
        await startShot(
          tester,
          (context) => _sheet(
            context,
            ConnectErrorSheet(
              info: describeConnectError(context.l10n, KdError(code), peerId: 'a40552016'),
            ),
          ),
          account: null,
          language: language,
          theme: theme,
          size: const Size(390, 700),
        );
        await settle(tester);
        await saveShot(tester, 'mobile-connect-error-$code-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);

      testWidgets('mobile registration error $code ($look)', (tester) async {
        await startShot(
          tester,
          // Scrolling gives the note the unbounded height it has on the home page.
          (_) => Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ServerErrorDetail(status: ServerStatus.error(code, 'register: refused')),
            ),
          ),
          account: null,
          language: language,
          theme: theme,
          size: const Size(390, 140),
        );
        await saveShot(tester, 'mobile-server-error-$code-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }
  }
}
