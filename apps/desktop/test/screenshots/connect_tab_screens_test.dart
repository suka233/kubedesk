// Renders reference images of the steps inside a tab that is connecting: the
// password, a changed device key, the security code while waiting for the other
// side, and a failed attempt (folded and unfolded), in a wide and a narrow
// window. It only runs when KD_SHOT_DIR names a folder to write them to, and
// needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/connect/connect_cards.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '_shot_support.dart';

/// Lets [by] pass in frames of 50 ms, as a window would draw them: the bricks
/// move frame by frame, and a single long pump would only draw the last one.
Future<void> _play(WidgetTester tester, Duration by) async {
  var left = by;
  while (left > Duration.zero) {
    final step = left > const Duration(milliseconds: 50) ? const Duration(milliseconds: 50) : left;
    await tester.pump(step);
    left -= step;
  }
}

const _wide = Size(960, 600);

// The smallest window the app allows, less the title bar and the tab strip.
const _tight = Size(940, 530);
const _narrow = Size(360, 640);

/// A test that draws pictures. The test engine draws shadows without their blur
/// unless told otherwise, and wants the switch put back before the test ends.
void shotTest(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) async {
    debugDisableShadows = false;
    try {
      await body(tester);
    } finally {
      debugDisableShadows = true;
    }
  }, skip: !canShoot);
}

void main() {
  setUpAll(() async {
    await loadShotFonts();
    Brand.productName = 'KubeDesk';
  });

  const looks = [
    ('zh-light', Brightness.light, Locale('zh')),
    ('en-dark', Brightness.dark, Locale('en')),
  ];

  for (final (look, brightness, locale) in looks) {
    final zh = locale.languageCode == 'zh';
    final peer = zh ? '设计部的 MacBook' : 'Design Mac mini';
    final base = DateTime(2026, 12, 1, 10);

    /// Opens a tab page of the app theme and brings it to [stage] with the bricks
    /// done falling, then lets [setUp] put whatever it wants into the tab.
    Future<ConnectionTab> pump(
      WidgetTester tester, {
      Size size = _wide,
      SessionStateKind stage = SessionStateKind.connecting,
      void Function(ConnectionTab tab)? setUp,
      Duration play = const Duration(milliseconds: 2200),
    }) async {
      shotSize(tester, size);
      SecondClock.source = () => base;
      addTearDown(() => SecondClock.source = DateTime.now);
      final tab = ConnectionTab(peer)..begin(usePassword: () {});
      if (stage != SessionStateKind.connecting) tab.stage(stage);
      await tester.pumpWidget(
        shotApp(
          ConnectionTabPage(connection: tab, onClose: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _play(tester, const Duration(milliseconds: 1800));
      setUp?.call(tab);
      await _play(tester, play);
      return tab;
    }

    void askPassword(
      ConnectionTab tab, {
      bool wrong = false,
      bool remember = true,
      String? notice,
    }) {
      tab.ask<PasswordEntry>(
        (answer) => ConnectPasswordCard(
          peerName: peer,
          wasWrong: wrong,
          canRemember: remember,
          notice: notice,
          onAnswer: answer,
        ),
        kind: ConnectCardKind.password,
      );
    }

    void askError(ConnectionTab tab, KdError error, {bool guest = false}) {
      final l = lookupAppLocalizations(locale);
      final info = describeConnectError(l, error, peerId: peer);
      tab.ask<ConnectErrorAction>(
        (answer) => ConnectErrorCard(info: info, onAction: answer),
        kind: ConnectCardKind.failure,
      );
    }

    shotTest('loading with the buttons $look', (tester) async {
      await pump(tester);
      await saveShot(tester, 'tab-0-loading-$look');
    });

    shotTest('password $look', (tester) async {
      await pump(tester, setUp: (tab) => askPassword(tab));
      await saveShot(tester, 'tab-1-password-$look');
    });

    shotTest('loading turns into the password card $look', (tester) async {
      final tab = await pump(tester);
      askPassword(tab);
      await _play(tester, const Duration(milliseconds: 100));
      await saveShot(tester, 'tab-40-transition-in-100ms-$look');
      await _play(tester, const Duration(milliseconds: 120));
      await saveShot(tester, 'tab-41-transition-in-220ms-$look');
      await _play(tester, const Duration(milliseconds: 600));
      tab.begin();
      await _play(tester, const Duration(milliseconds: 150));
      await saveShot(tester, 'tab-42-transition-out-150ms-$look');
    });

    shotTest('password refused $look', (tester) async {
      await pump(tester, setUp: (tab) => askPassword(tab, wrong: true));
      await tester.enterText(find.byType(TextField), 'hunter2');
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'tab-2-password-wrong-$look');
    });

    shotTest('password after the saved one failed $look', (tester) async {
      final l = lookupAppLocalizations(locale);
      await pump(
        tester,
        setUp: (tab) => askPassword(tab, notice: l.connectSavedPasswordRejectedAsk),
      );
      await saveShot(tester, 'tab-3-password-saved-rejected-$look');
    });

    shotTest('password typed $look', (tester) async {
      await pump(tester, setUp: (tab) => askPassword(tab));
      await tester.enterText(find.byType(TextField), 'correct horse');
      await tester.tap(find.byKey(const ValueKey('remember-password')));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'tab-4-password-typed-$look');
    });

    shotTest('device key changed $look', (tester) async {
      await pump(
        tester,
        stage: SessionStateKind.authenticating,
        setUp: (tab) => tab.ask<bool>(
          (answer) => ConnectKeyChangedCard(peerName: peer, onAnswer: answer),
          kind: ConnectCardKind.identity,
        ),
      );
      await saveShot(tester, 'tab-5-key-changed-$look');
      await tester.tap(find.byKey(const ValueKey('confirm-new-identity')));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'tab-6-key-changed-confirmed-$look');
    });

    shotTest('security code while waiting $look', (tester) async {
      await pump(
        tester,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => tab.sas('483921'),
      );
      await saveShot(tester, 'tab-7-sas-$look');
    });

    shotTest('security code and a notice $look', (tester) async {
      final l = lookupAppLocalizations(locale);
      await pump(
        tester,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => tab
          ..begin(notice: l.connectSavedPasswordRejected, usePassword: () {})
          ..stage(SessionStateKind.waitingApproval)
          ..sas('483921'),
      );
      await saveShot(tester, 'tab-8-sas-notice-$look');
    });

    shotTest('waiting without a code $look', (tester) async {
      await pump(tester, stage: SessionStateKind.waitingApproval);
      await saveShot(tester, 'tab-9-waiting-$look');
    });

    shotTest('failed attempts $look', (tester) async {
      await pump(
        tester,
        setUp: (tab) => askError(tab, const KdError(KdErrorCode.offline)),
      );
      await saveShot(tester, 'tab-10-error-offline-$look');
      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await _play(tester, const Duration(milliseconds: 500));
      await saveShot(tester, 'tab-11-error-offline-details-$look');
    });

    shotTest('failed attempts with a message $look', (tester) async {
      await pump(
        tester,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => askError(
          tab,
          const KdError.withReason(
            KdErrorCode.network,
            'quic_idle_timeout',
            'connection closed: idle timeout after 30s',
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await _play(tester, const Duration(milliseconds: 500));
      await saveShot(tester, 'tab-12-error-network-details-$look');
    });

    shotTest('declined, server unreachable, not found, wrong server key $look', (tester) async {
      await pump(
        tester,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => askError(tab, const KdError(KdErrorCode.rejected)),
      );
      await saveShot(tester, 'tab-13-error-declined-$look');
      await pump(
        tester,
        setUp: (tab) => askError(tab, const KdError(KdErrorCode.serverUnavailable)),
      );
      await saveShot(tester, 'tab-14-error-server-$look');
      await pump(tester, setUp: (tab) => askError(tab, const KdError(KdErrorCode.notFound)));
      await saveShot(tester, 'tab-15-error-not-found-$look');
      await pump(
        tester,
        setUp: (tab) => askError(tab, const KdError(KdErrorCode.serverKeyMismatch)),
      );
      await saveShot(tester, 'tab-16-error-server-key-$look');
    });

    shotTest('smallest window $look', (tester) async {
      await pump(tester, size: _tight, setUp: (tab) => askPassword(tab));
      await saveShot(tester, 'tab-20-tight-password-$look');
      await pump(
        tester,
        size: _tight,
        stage: SessionStateKind.authenticating,
        setUp: (tab) => tab.ask<bool>(
          (answer) => ConnectKeyChangedCard(peerName: peer, onAnswer: answer),
          kind: ConnectCardKind.identity,
        ),
      );
      await saveShot(tester, 'tab-21-tight-key-changed-$look');
      await pump(
        tester,
        size: _tight,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => tab.sas('483921'),
      );
      await saveShot(tester, 'tab-22-tight-sas-$look');
    });

    shotTest('narrow window $look', (tester) async {
      await pump(tester, size: _narrow, setUp: (tab) => askPassword(tab));
      await saveShot(tester, 'tab-30-narrow-password-$look');
      await pump(tester, size: _narrow, setUp: (tab) => askPassword(tab, wrong: true));
      await saveShot(tester, 'tab-31-narrow-password-wrong-$look');
      await pump(
        tester,
        size: _narrow,
        stage: SessionStateKind.authenticating,
        setUp: (tab) => tab.ask<bool>(
          (answer) => ConnectKeyChangedCard(peerName: peer, onAnswer: answer),
          kind: ConnectCardKind.identity,
        ),
      );
      await saveShot(tester, 'tab-32-narrow-key-changed-$look');
      await pump(
        tester,
        size: _narrow,
        stage: SessionStateKind.waitingApproval,
        setUp: (tab) => tab.sas('483921'),
      );
      await saveShot(tester, 'tab-33-narrow-sas-$look');
      await pump(
        tester,
        size: _narrow,
        setUp: (tab) => askError(tab, const KdError(KdErrorCode.timeout)),
      );
      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await _play(tester, const Duration(milliseconds: 500));
      await saveShot(tester, 'tab-34-narrow-error-details-$look');
    });
  }
}
