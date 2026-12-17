// Renders reference images of the fourth round of Nearby devices on the desktop: the security
// code that the sender shows while it waits for the other device to allow (the cast dialog, the
// list, the dialogs of second screens), the same code on the question about a cast that comes,
// the ways a cast can end (replaced by another device's cast, the connection lost, a policy), and
// the second screens with the refresh rate after their size. It only runs when KD_SHOT_DIR names
// a folder to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default:
// a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/host/cast_offer_page.dart';
import 'package:kubedesk_desktop/features/nearby/cast_send_dialog.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_dialogs.dart';

import '../features/nearby/_cast_fakes.dart';
import '../features/nearby/_nearby_env.dart';
import '../features/nearby/_second_fakes.dart';
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

const _tall = Size(1180, 1000);
const _list = Size(1180, 1250);
const _tablet = 'tablet';

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, 'desktop-near4-$name');
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, brightness, locale) in _looks) {
    /// The page, with [cast] and [second] behind it.
    Future<NearbyEnv> pumpPage(
      WidgetTester tester, {
      FakeCast? cast,
      FakeSecondScreen? second,
      Size size = _tall,
    }) async {
      final env = await NearbyEnv.create(
        tester,
        cast: cast,
        second: second,
        options: const MockOptions.test(
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          NearbyPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      return env;
    }

    Future<void> openCastDialog(WidgetTester tester, String id) async {
      final target = castTestTargets.firstWhere((t) => t.id == id);
      unawaited(showCastDialog(tester.element(find.byType(NearbyPage)), target: target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> startCast(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
    }

    // The sender waits for the other device to allow --------------------------------------------

    testWidgets('the cast dialog while the other device is asked to allow ($look)', (tester) async {
      final env = await pumpPage(tester);
      final fake = env.cast!;
      await openCastDialog(tester, _tablet);
      await startCast(tester);
      fake.active.last.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'cast-dialog-sas-$look');
      await tester.pumpWidget(const SizedBox());

      // Allowed without a person (a cast code, a trusted device): no code, nothing to compare.
      final env2 = await pumpPage(tester);
      await openCastDialog(tester, _tablet);
      await startCast(tester);
      env2.cast!.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'cast-dialog-no-code-$look');
    }, skip: !canShoot);

    testWidgets('the list of casts keeps the code in sight ($look)', (tester) async {
      final env = await pumpPage(tester);
      final fake = env.cast!;
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      fake.startCast(castTestTargets[1], const CastOptions(source: castTestScreen)).result.ignore();
      fake.active.last.moveTo(CastSendingPhase.waitingApproval, sas: '271828');
      await flush(tester);
      await _shot(tester, 'nearby-sending-sas-$look');
    }, skip: !canShoot);

    // The question about a cast ---------------------------------------------------------------

    testWidgets('the question about a cast shows the code to compare ($look)', (tester) async {
      Future<void> offerShot(
        String name, {
        bool control = false,
        bool replaces = false,
        double height = 816,
      }) async {
        final env = await NearbyEnv.create(tester, fake: false);
        final cast = env.client.mockCast;
        await cast.setReceiving(true);
        if (replaces) await tester.runAsync(() => cast.simulateOffer().accept());
        final offer = cast.simulateOffer(allowControl: control);
        shotSize(tester, Size(440, height));
        await tester.pumpWidget(
          shotApp(
            CastOfferPage(
              request: offer,
              offer: offer,
              onClose: () {},
              now: () => offer.expiresAt.subtract(const Duration(seconds: 28)),
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await _shot(tester, name);
        await tester.pumpWidget(const SizedBox());
        await cast.setReceiving(false);
      }

      await offerShot('cast-offer-sas-$look');
      await offerShot('cast-offer-sas-replaces-$look', replaces: true, height: 892);
    }, skip: !canShoot);

    // How a cast ended ---------------------------------------------------------------------------

    testWidgets('a cast that another device replaced ($look)', (tester) async {
      final env = await pumpPage(tester);
      final fake = env.cast!;
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      await flush(tester);
      fake.active.single.moveTo(CastSendingPhase.ended, reason: 'replaced');
      await flush(tester);
      await _shot(tester, 'end-replaced-note-$look');
      await tester.pumpWidget(const SizedBox());

      // Replaced while it still connected: the dialog says so, and offers another try.
      final env2 = await pumpPage(tester);
      await openCastDialog(tester, _tablet);
      await startCast(tester);
      env2.cast!.fail('replaced');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'end-replaced-dialog-$look');
    }, skip: !canShoot);

    testWidgets('the other ways a cast ends ($look)', (tester) async {
      for (final (name, reason) in [
        ('network', 'network'),
        ('remote', 'remote'),
        ('policy', KdErrorCode.castPolicyDenied),
        ('app-closed', KdErrorCode.nearAppClosed),
      ]) {
        final env = await pumpPage(tester);
        final fake = env.cast!;
        fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
        fake.goLive();
        await flush(tester);
        fake.active.single.moveTo(CastSendingPhase.ended, reason: reason);
        await flush(tester);
        await _shot(tester, 'end-$name-note-$look');
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: !canShoot);

    // Second screens -----------------------------------------------------------------------------

    testWidgets('making a device a second screen waits for it to allow ($look)', (tester) async {
      final second = FakeSecondScreen();
      await pumpPage(tester, second: second, size: _list);
      final target = castTestTargets.firstWhere((t) => t.id == _tablet);
      unawaited(
        showUseAsSecondScreenDialog(tester.element(find.byType(NearbyPage)), target: target),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      second.waitForApproval(sas: '314159');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'second-use-sas-$look');
    }, skip: !canShoot);

    testWidgets('being the second screen of a computer waits for it to allow ($look)', (
      tester,
    ) async {
      final second = FakeSecondScreen();
      await pumpPage(tester, second: second, size: _list);
      unawaited(showBecomeSecondScreenDialog(tester.element(find.byType(NearbyPage))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      second.stage(SessionStateKind.waitingApproval);
      second.sas('271828');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'second-become-sas-$look');
    }, skip: !canShoot);

    testWidgets('the list of second screens, one waiting and one with its refresh rate ($look)', (
      tester,
    ) async {
      final second = FakeSecondScreen();
      await pumpPage(tester, second: second, size: _list);
      second.useAsSecondScreen(castTestTargets[1], side: SecondScreenSide.right);
      second.connect(width: 2732, height: 2048, refreshHz: 120);
      second.useAsSecondScreen(castTestTargets[0], side: SecondScreenSide.left);
      second.waitForApproval(sas: '314159');
      await flush(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('nearby-second-screen')));
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'second-list-rate-$look');
    }, skip: !canShoot);
  }
}
