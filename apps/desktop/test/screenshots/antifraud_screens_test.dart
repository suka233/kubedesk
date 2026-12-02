// Renders reference images of the scam warnings and the two server refusals: the confirmation
// window for a first contact (counting down, unlocked) and for a controller seen before, the
// settings that govern the warning, and the "disabled by the server" and "too many attempts"
// explanations. It only runs when KD_SHOT_DIR names a folder to write them to, and needs a
// system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/home/server_error_note.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/features/settings/fixed_password_dialog.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/host/_host_harness.dart';
import '_shot_support.dart';

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

const _pairs = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// Scrolls so that [target] sits [alignment] of the way down the window.
Future<void> _scrollTo(WidgetTester tester, Finder target, double alignment) async {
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

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the confirmation window for a new controller ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final request = env.client.simulateIncomingRequest(
        requireApproval: true,
        firstContact: true,
      );
      shotSize(tester, const Size(440, 660 + HostCoordinator.scamWarningExtraHeight));
      await tester.pumpWidget(
        shotApp(
          IncomingRequestPage(request: request, onClose: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await saveShot(tester, 'desktop-confirm-first-contact-counting-$name');

      await tester.pump(const Duration(seconds: 3));
      // The button takes a moment to change colour once it opens up.
      await tester.pump(const Duration(milliseconds: 300));
      await saveShot(tester, 'desktop-confirm-first-contact-unlocked-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);

    testWidgets('the confirmation window for a controller seen before ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final request = env.client.simulateIncomingRequest(requireApproval: true);
      shotSize(tester, const Size(440, 660));
      await tester.pumpWidget(
        shotApp(
          IncomingRequestPage(request: request, onClose: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'desktop-confirm-seen-before-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);
  }

  for (final (brightness, language, name) in _pairs) {
    testWidgets('the settings that govern the warning ($name)', (tester) async {
      await HostEnv.create(tester);
      shotSize(tester, const Size(900, 900));
      await tester.pumpWidget(
        shotApp(
          SettingsPage(onBack: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();

      // Choosing "connect directly when the password is correct" brings up the reminder.
      final direct = find.byKey(const ValueKey('settings-accept-passwordDirect'));
      await _scrollTo(tester, direct, 0.25);
      await tester.tap(direct);
      await tester.pumpAndSettle();
      await _scrollTo(tester, direct, 0.15);
      await saveShot(tester, 'desktop-settings-accept-note-$name');

      // The switch that turns the warning on and off.
      await _scrollTo(tester, find.byKey(const ValueKey('settings-fraud-warnings')), 0.3);
      await saveShot(tester, 'desktop-settings-fraud-switch-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);

    testWidgets('the fixed password dialog with its reminder ($name)', (tester) async {
      await HostEnv.create(tester);
      shotSize(tester, const Size(720, 700));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showFixedPasswordDialog(context),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'desktop-fixed-password-note-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);

    for (final code in [KdErrorCode.blocked, KdErrorCode.rateLimited]) {
      testWidgets('the $code connection error ($name)', (tester) async {
        shotSize(tester, const Size(720, 480));
        await tester.pumpWidget(
          shotApp(
            Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ConnectErrorDialog(
                      info: describeConnectError(
                        context.l10n,
                        KdError(code),
                        peerId: 'a40552016',
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await saveShot(tester, 'desktop-connect-error-$code-$name');
        await tester.pumpWidget(const SizedBox());
      }, skip: !canShoot);
    }

    for (final code in [KdErrorCode.blocked, KdErrorCode.rateLimited]) {
      testWidgets('the $code registration error ($name)', (tester) async {
        shotSize(tester, const Size(420, 150));
        await tester.pumpWidget(
          shotApp(
            // Scrolling gives the note the unbounded height it has in the device card.
            SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ServerErrorNote(status: ServerStatus.error(code, 'register: refused')),
            ),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await saveShot(tester, 'desktop-server-error-$code-$name');
        await tester.pumpWidget(const SizedBox());
      }, skip: !canShoot);
    }
  }
}
