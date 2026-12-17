// Renders reference images of the fourth round of Nearby devices on a phone and a tablet: the
// security code that the sender shows while it waits for the other device to allow (the sheet, the
// list and the bar over the pages), the same code on the question about a cast that comes, the
// ways a cast can end (replaced by another device's cast, the connection lost, a broadcast
// stopped), and the second screens with the refresh rate after their size. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';

import '../support/cast_fakes.dart';
import '../support/second_screen_fakes.dart';
import '_shot_support.dart';

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, name);
}

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

const _phone = Size(390, 844);
const _small = Size(320, 640);
const _tabletPortrait = Size(820, 1180);

/// Moves the page so that [finder] is [alignment] of the way down the screen (0 is the top).
Future<void> _scrollTo(WidgetTester tester, Finder finder, {double alignment = 0.0}) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
  await tester.pump();
  unawaited(
    Scrollable.ensureVisible(
      tester.element(finder),
      alignment: alignment,
      duration: const Duration(milliseconds: 10),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _openSheet(WidgetTester tester, String targetId) async {
  final row = find.byKey(ValueKey('cast-target-$targetId'));
  await _scrollTo(tester, row, alignment: 0.3);
  await tester.tap(row);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('cast-start')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, language, theme) in _looks) {
    Future<FakeCast> startCast(
      WidgetTester tester, {
      FakeCast? cast,
      Size size = _phone,
      double textScale = 1,
      DevicePlatform platform = DevicePlatform.android,
    }) => startCastShot(
      tester,
      (_) => const NearbyPage(),
      cast: cast,
      language: language,
      theme: theme,
      size: size,
      textScale: textScale,
      platform: platform,
    );

    // The sender waits for the other device to allow ----------------------------------------

    testWidgets('the sheet while the other device is asked to allow ($look)', (tester) async {
      final fake = await startCast(tester);
      await _openSheet(tester, 'tablet');
      await _start(tester);
      await _shot(tester, 'mobile-sas-sheet-connecting-$look');
      fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-sas-sheet-waiting-$look');
      await tester.pumpWidget(const SizedBox());

      // A device that lets this one in without a person (a cast code): no code, nothing to say.
      final trusted = await startCast(tester);
      await _openSheet(tester, 'living-room');
      await _start(tester);
      trusted.active.single.moveTo(CastSendingPhase.waitingApproval);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-sas-sheet-no-code-$look');
    }, skip: !canShoot);

    testWidgets('the sheet on a small phone in large text, and on a tablet ($look)', (
      tester,
    ) async {
      var fake = await startCast(tester, size: _small, textScale: 1.5);
      await _openSheet(tester, 'tablet');
      await _start(tester);
      fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-sas-sheet-small-$look');
      await tester.pumpWidget(const SizedBox());

      fake = await startCast(tester, size: _tabletPortrait);
      await _openSheet(tester, 'tablet');
      await _start(tester);
      fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-sas-sheet-tablet-$look');
    }, skip: !canShoot);

    testWidgets('the list and the bar over the pages while it waits ($look)', (tester) async {
      // An iPhone or iPad: the cast goes on in the background once the broadcast has started, so
      // the sheet can be put away and the code stays in sight.
      final fake = await startCast(
        tester,
        cast: FakeCast(broadcast: true),
        platform: DevicePlatform.ios,
      );
      await _openSheet(tester, 'tablet');
      await _start(tester);
      fake.active.single.moveTo(CastSendingPhase.connecting);
      fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      Navigator.of(tester.element(find.byKey(const ValueKey('cast-cancel')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _scrollTo(tester, find.byKey(const ValueKey('cast-sas-fake-1')), alignment: 0.4);
      await _shot(tester, 'mobile-sas-bar-list-$look');
    }, skip: !canShoot);

    // The question about a cast ----------------------------------------------------------------

    testWidgets('the question about a cast shows the code to compare ($look)', (tester) async {
      for (final (name, size, scale) in [
        ('phone', _phone, 1.0),
        ('small', _small, 1.5),
        ('tablet', _tabletPortrait, 1.0),
      ]) {
        late CastOffer offer;
        final client = await startMockShot(
          tester,
          (context) => HostApprovalPage(
            request: offer,
            onClose: () {},
            now: () => offer.expiresAt.subtract(const Duration(seconds: 28)),
          ),
          language: language,
          theme: theme,
          size: size,
          textScale: scale,
          prepare: (client) async {
            await client.mockCast.setReceiving(true);
            offer = client.mockCast.simulateOffer();
          },
        );
        await _shot(tester, 'mobile-sas-offer-$name-$look');
        await tester.pumpWidget(const SizedBox());
        await client.mockCast.setReceiving(false);
      }
    }, skip: !canShoot);

    // How a cast ended --------------------------------------------------------------------------

    testWidgets('a cast that another device replaced ($look)', (tester) async {
      var fake = await startCast(tester);
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      await tester.pump();
      fake.active.single.moveTo(CastSendingPhase.ended, reason: 'replaced');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _scrollTo(tester, find.byKey(const ValueKey('cast-end-note')), alignment: 0.3);
      await _shot(tester, 'mobile-end-replaced-note-$look');
      await tester.pumpWidget(const SizedBox());

      // Replaced while it still connected: the sheet says so, and offers another try.
      fake = await startCast(tester);
      await _openSheet(tester, 'tablet');
      await _start(tester);
      fake.fail('replaced');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _shot(tester, 'mobile-end-replaced-sheet-$look');
    }, skip: !canShoot);

    testWidgets('the other ways a cast ends ($look)', (tester) async {
      for (final (name, reason) in [
        ('network', 'network'),
        ('remote', 'remote'),
        ('policy', KdErrorCode.castPolicyDenied),
        ('app-closed', KdErrorCode.nearAppClosed),
      ]) {
        final fake = await startCast(tester);
        fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
        fake.goLive();
        await tester.pump();
        fake.active.single.moveTo(CastSendingPhase.ended, reason: reason);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await _scrollTo(tester, find.byKey(const ValueKey('cast-end-note')), alignment: 0.3);
        await _shot(tester, 'mobile-end-$name-note-$look');
        await tester.pumpWidget(const SizedBox());
      }

      // A system broadcast that was stopped from Control Center.
      final fake = await startCast(
        tester,
        cast: FakeCast(broadcast: true),
        platform: DevicePlatform.ios,
      );
      await _openSheet(tester, 'tablet');
      await _start(tester);
      fake.active.single.moveTo(CastSendingPhase.live);
      await tester.pump();
      fake.active.single.moveTo(CastSendingPhase.ended, reason: 'normal');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _shot(tester, 'mobile-end-broadcast-sheet-$look');
    }, skip: !canShoot);

    // Second screens -----------------------------------------------------------------------------

    Future<FakeSecondScreen> second(
      WidgetTester tester, {
      Size size = _phone,
      double textScale = 1,
    }) => startSecondShot(
      tester,
      asRoute((_) => const NearbyPage()),
      language: language,
      theme: theme,
      size: size,
      textScale: textScale,
    );

    testWidgets('the sheet of a second screen waits for the computer to allow ($look)', (
      tester,
    ) async {
      final fake = await second(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('second-open')), alignment: 0.5);
      await tester.tap(find.byKey(const ValueKey('second-open')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const ValueKey('second-host-192.0.2.24:5000')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.byKey(const ValueKey('second-connect')));
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      fake.stage(SessionStateKind.waitingApproval);
      fake.sas('271828');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _shot(tester, 'mobile-sas-second-sheet-$look');
    }, skip: !canShoot);

    testWidgets('the list of second screens, one waiting and one with its refresh rate ($look)', (
      tester,
    ) async {
      final fake = await second(tester, size: _tabletPortrait);
      fake.connect(name: 'Studio Mac', width: 2732, height: 2048, refreshHz: 120);
      await tester.pump();
      await tester.pump();
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-second-screen')), alignment: 0.02);
      await _shot(tester, 'mobile-second-rate-$look');
      await tester.pumpWidget(const SizedBox());

      final waiting = await second(tester, size: _tabletPortrait);
      waiting.waitForApproval(name: 'Office PC', sas: '314159');
      await tester.pump();
      await tester.pump();
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-second-screen')), alignment: 0.02);
      await _shot(tester, 'mobile-sas-second-list-$look');
    }, skip: !canShoot);
  }
}
