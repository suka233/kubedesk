// Renders reference images of the scam-warning switch an administrator turned off and of the
// explanations shown while the server keeps turning this computer away (on the home card and in
// the server settings). It only runs when KD_SHOT_DIR names a folder to write them to, and needs
// a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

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

ServerStatus _refused(String reason) => ServerStatus.connecting(
  retryAt: DateTime.now().add(const Duration(seconds: 40)),
  retryReason: reason,
);

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the switch turned off by an administrator ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      shotSize(tester, const Size(900, 900));
      await tester.pumpWidget(
        shotApp(
          SettingsPage(onBack: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      env.client.simulateHostSecurity(
        const HostSecuritySettings(fraudWarnings: false, managed: {'fraudWarnings'}),
      );
      await tester.pumpAndSettle();
      await _scrollTo(tester, find.byKey(const ValueKey('settings-fraud-warnings')), 0.3);
      await saveShot(tester, 'desktop-settings-fraud-managed-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);

    for (final (code, reason) in [
      ('blocked', KdErrorCode.blocked),
      ('rate_limited', KdErrorCode.rateLimited),
    ]) {
      testWidgets('the home card while the server keeps refusing: $code ($name)', (tester) async {
        final env = await HostEnv.create(tester);
        shotSize(tester, const Size(520, 640));
        await tester.pumpWidget(
          shotApp(
            const SingleChildScrollView(padding: EdgeInsets.all(24), child: DeviceCard()),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        env.client.setServerStatus(_refused(reason));
        await tester.pump(const Duration(milliseconds: 100));
        await saveShot(tester, 'desktop-reconnect-reason-$code-$name');
        await tester.pumpWidget(const SizedBox());
      }, skip: !canShoot);
    }
  }

  for (final (brightness, language, name) in _pairs) {
    testWidgets('the server settings while the server keeps refusing ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      shotSize(tester, const Size(900, 700));
      await tester.pumpWidget(
        shotApp(
          SettingsPage(onBack: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      env.client.setServerStatus(_refused(KdErrorCode.blocked));
      // The pill pulses for as long as the app is reconnecting, so the page never settles: the
      // scroll is driven frame by frame.
      await tester.pump(const Duration(milliseconds: 100));
      final note = find.byKey(const ValueKey('server-retry-note'));
      unawaited(
        Scrollable.ensureVisible(
          tester.element(note),
          alignment: 0.5,
          duration: const Duration(milliseconds: 10),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await saveShot(tester, 'desktop-settings-server-refused-$name');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);
  }
}
