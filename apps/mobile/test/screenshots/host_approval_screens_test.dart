// Renders reference images of the approval page that asks the person holding the phone to let a
// controller in (for a controller never seen before, counting down and unlocked, and for one seen
// before), of the scam-warning switch an administrator turned off, and of the home screen
// explaining why the server keeps turning the phone away. It only runs when KD_SHOT_DIR names a
// folder to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a
// macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';

import '_shot_support.dart';

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

const _phone = Size(390, 844);
const _small = Size(360, 640);

class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

/// The approval page for a request on its own clock, which the test moves by whole seconds.
class _Approval {
  _Approval({required this.firstContact});

  final bool firstContact;
  MockIncomingRequest? request;
  _Clock? clock;

  Widget page(BuildContext context) {
    final r = request ??= (KubeDeskClient.instance as MockKubeDeskClient).simulateIncomingRequest(
      controllerName: 'Remote Laptop',
      requireApproval: true,
      firstContact: firstContact,
    );
    clock ??= _Clock(r.expiresAt.subtract(const Duration(seconds: 30)));
    return HostApprovalPage(request: r, onClose: () {}, now: clock!.call);
  }

  /// Lets [seconds] go by on both the page's timer and its clock.
  Future<void> wait(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      clock!.value = clock!.value.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
  }
}

Future<void> _show(
  WidgetTester tester,
  _Approval approval,
  String name, {
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = _phone,
  List<(int, String)> shots = const [],
}) async {
  await startShot(
    tester,
    approval.page,
    account: null,
    language: language,
    theme: theme,
    size: size,
  );
  var elapsed = 0;
  for (final (at, shot) in shots) {
    await approval.wait(tester, at - elapsed);
    elapsed = at;
    // The Allow button takes a moment to change colour once it opens up.
    await tester.pump(const Duration(milliseconds: 300));
    await saveShot(tester, '$shot-$name');
  }
  await tester.pumpWidget(const SizedBox());
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, language, theme) in _looks) {
    testWidgets('approval page for a new controller ($look)', (tester) async {
      await _show(
        tester,
        _Approval(firstContact: true),
        look,
        language: language,
        theme: theme,
        shots: const [
          (2, 'mobile-approval-first-contact-counting'),
          (5, 'mobile-approval-first-contact-unlocked'),
        ],
      );
    }, skip: !canShoot);

    testWidgets('approval page for a controller seen before ($look)', (tester) async {
      await _show(
        tester,
        _Approval(firstContact: false),
        look,
        language: language,
        theme: theme,
        shots: const [(0, 'mobile-approval-seen-before')],
      );
    }, skip: !canShoot);

    testWidgets('the scam-warning switch turned off by an administrator ($look)', (tester) async {
      final client = await startShot(
        tester,
        (_) => const SettingsPage(),
        account: null,
        language: language,
        theme: theme,
        size: _phone,
      );
      client.simulateHostSecurity(
        const HostSecuritySettings(fraudWarnings: false, managed: {'fraudWarnings'}),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('settings-fraud-managed'));
      await tester.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).first);
      unawaited(
        Scrollable.ensureVisible(
          tester.element(row),
          alignment: 0.3,
          duration: const Duration(milliseconds: 10),
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-settings-fraud-managed-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    for (final (code, reason) in [
      ('blocked', KdErrorCode.blocked),
      ('rate_limited', KdErrorCode.rateLimited),
    ]) {
      testWidgets('home while the server keeps refusing: $code ($look)', (tester) async {
        final client = await startShot(
          tester,
          (_) => const HomePage(),
          account: null,
          language: language,
          theme: theme,
          size: const Size(390, 560),
        );
        client.setServerStatus(
          ServerStatus.connecting(
            retryAt: DateTime.now().add(const Duration(seconds: 40)),
            retryReason: reason,
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await saveShot(tester, 'mobile-reconnect-reason-$code-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }
  }

  for (final (look, language, theme) in [_looks[0], _looks[3]]) {
    testWidgets('approval page on a small phone ($look)', (tester) async {
      await _show(
        tester,
        _Approval(firstContact: true),
        look,
        language: language,
        theme: theme,
        size: _small,
        shots: const [(2, 'mobile-approval-small-phone')],
      );
    }, skip: !canShoot);

    testWidgets('approval page with the permissions open ($look)', (tester) async {
      final approval = _Approval(firstContact: false);
      await startShot(
        tester,
        approval.page,
        account: null,
        language: language,
        theme: theme,
        size: _phone,
      );
      final toggle = find.byKey(const ValueKey('host-permissions-toggle'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -400));
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-approval-permissions-open-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
