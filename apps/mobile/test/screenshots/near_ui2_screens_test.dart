// Renders reference images of the second round of Nearby devices on a phone and a tablet: the
// broadcast step of an iPhone or iPad, the question about a cast that comes, the question when
// going back from a received cast, the page of receiving with its title, the second screen card in
// each of its states, the sheet that connects to a computer, the screen that is the second screen
// of a computer, and the card that says keyboard and mouse sharing is done on a computer. It only
// runs when KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese
// glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/features/nearby/cast_broadcast_picker.dart';
import 'package:kubedesk_mobile/features/nearby/cast_view_page.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';
import 'package:kubedesk_mobile/features/nearby/second_screen_view_page.dart';

import '../support/cast_fakes.dart';
import '../support/second_screen_fakes.dart';
import '_shot_support.dart';

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

const _phone = Size(390, 844);
const _landscape = Size(844, 390);
const _tabletPortrait = Size(820, 1180);
const _tabletLandscape = Size(1180, 820);

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, name);
}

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

Future<void> _openCastSheet(WidgetTester tester, String targetId) async {
  final row = find.byKey(ValueKey('cast-target-$targetId'));
  await _scrollTo(tester, row, alignment: 0.3);
  await tester.tap(row);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

IncomingCast _incoming({bool control = false}) {
  final session = MockRemoteSession(
    options: const MockOptions.test(),
    sessionId: 'in-1',
    peerId: 'studio-laptop',
    peerName: 'Studio Laptop',
    viewOnly: !control,
  );
  addTearDown(session.close);
  return IncomingCast(
    sessionId: 'in-1',
    fromId: 'studio-laptop',
    fromName: 'Studio Laptop',
    sourceName: 'Main Display',
    controlAllowed: control,
    session: session,
  );
}

void main() {
  setUpAll(loadShotFonts);
  setUp(() => CastBroadcastPicker.standIn = true);
  tearDown(() => CastBroadcastPicker.standIn = false);

  for (final (look, language, theme) in _looks) {
    // The iPhone and iPad broadcast -------------------------------------------------------

    Future<FakeCast> broadcast(WidgetTester tester, Size size) => startCastShot(
      tester,
      asRoute((_) => const NearbyPage()),
      cast: FakeCast(broadcast: true),
      language: language,
      theme: theme,
      size: size,
      platform: DevicePlatform.ios,
    );

    testWidgets('the broadcast step of an iPhone ($look)', (tester) async {
      final fake = await broadcast(tester, _phone);
      await _openCastSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-ios-broadcast-$look');

      // The sheet is put away: the bar and the line of the list keep the step reachable.
      await tester.tapAt(const Offset(195, 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-ios-broadcast-bar-$look');

      fake.active.single.moveTo(CastSendingPhase.connecting);
      await tester.pump();
      await tester.pump();
      await _shot(tester, 'mobile-ios-broadcast-after-$look');
      await fake.stopSending();
    }, skip: !canShoot);

    testWidgets('the broadcast step of an iPad ($look)', (tester) async {
      final fake = await broadcast(tester, _tabletPortrait);
      await _openCastSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-ios-broadcast-tablet-$look');
      await fake.stopSending();
    }, skip: !canShoot);

    testWidgets('the broadcast step on a phone on its side ($look)', (tester) async {
      final fake = await broadcast(tester, _landscape);
      await _openCastSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-ios-broadcast-landscape-$look');
      await fake.stopSending();
    }, skip: !canShoot);

    // Fixes of the review -----------------------------------------------------------------

    testWidgets('the question about a cast has no security code ($look)', (tester) async {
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
        prepare: (client) async {
          await client.mockCast.setReceiving(true);
          offer = client.mockCast.simulateOffer();
        },
      );
      for (var i = 0; i < kFirstContactAllowDelaySeconds; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await _shot(tester, 'mobile-offer-no-code-$look');
      await tester.pumpWidget(const SizedBox());
      await client.mockCast.setReceiving(false);
    }, skip: !canShoot);

    testWidgets('going back from a received cast asks ($look)', (tester) async {
      await startCastShot(
        tester,
        asRoute((_) => CastViewPage(incoming: _incoming())),
        language: language,
        theme: theme,
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-viewer-stop-question-$look');
      await tester.tap(find.byKey(const ValueKey('cast-viewer-keep')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(kCastBarStay);
    }, skip: !canShoot);

    testWidgets('the page of receiving has its title and the way back ($look)', (tester) async {
      final fake = await startCastShot(
        tester,
        asRoute((_) => const NearbyPage()),
        language: language,
        theme: theme,
      );
      fake.publish(receiving: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _scrollTo(tester, find.byKey(const ValueKey('cast-receive-switch')), alignment: 0.05);
      await _shot(tester, 'mobile-receive-title-$look');
      // Back at the top of the page, with the title in the bar.
      await tester.fling(find.byType(Scrollable).first, const Offset(0, 3000), 3000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _shot(tester, 'mobile-nearby-title-$look');
    }, skip: !canShoot);

    // Second screen -----------------------------------------------------------------------

    Future<FakeSecondScreen> second(
      WidgetTester tester, {
      Size size = _phone,
      FakeSecondScreen? fake,
      double textScale = 1,
    }) => startSecondShot(
      tester,
      asRoute((_) => const NearbyPage()),
      fake: fake,
      language: language,
      theme: theme,
      size: size,
      textScale: textScale,
    );

    Future<void> openSheet(WidgetTester tester) async {
      await _scrollTo(tester, find.byKey(const ValueKey('second-open')), alignment: 0.5);
      await tester.tap(find.byKey(const ValueKey('second-open')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets('the second screen card and the card for the keyboard ($look)', (tester) async {
      await second(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-second-screen')), alignment: 0.02);
      await _shot(tester, 'mobile-second-card-$look');
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-keyboard')), alignment: 0.1);
      await _shot(tester, 'mobile-kvm-note-$look');
      await tester.pumpWidget(const SizedBox());

      await second(tester, size: _tabletLandscape);
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-second-screen')), alignment: 0.02);
      await _shot(tester, 'mobile-second-card-tablet-$look');
    }, skip: !canShoot);

    testWidgets('the sheet that connects to a computer ($look)', (tester) async {
      final fake = await second(tester);
      await openSheet(tester);
      await _shot(tester, 'mobile-second-sheet-$look');
      await tester.tap(find.byKey(const ValueKey('second-host-192.0.2.24:5000')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('side-left')));
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'mobile-second-sheet-side-$look');

      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-second-connecting-$look');
      fake.stage(SessionStateKind.waitingApproval);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-second-waiting-$look');
      fake.fail(KdErrorCode.wrongPassword);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-second-error-password-$look');
    }, skip: !canShoot);

    testWidgets('the reasons a second screen cannot be set up ($look)', (tester) async {
      for (final (name, code) in [
        ('policy', KdErrorCode.secondScreenPolicyDenied),
        ('rejected', KdErrorCode.secondScreenRejected),
        ('nodriver', KdErrorCode.secondScreenNoDriver),
        ('offline', KdErrorCode.offline),
      ]) {
        final fake = await second(tester);
        await openSheet(tester);
        await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
        await tester.tap(find.byKey(const ValueKey('second-connect')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        fake.fail(code);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(tester, 'mobile-second-error-$name-$look');
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: !canShoot);

    testWidgets('the second screens that are set up ($look)', (tester) async {
      final fake = await second(tester);
      final screen = fake.connect(name: 'Studio Mac');
      await tester.pump();
      await tester.pump();
      await _scrollTo(tester, find.byKey(const ValueKey('nearby-second-screen')), alignment: 0.02);
      await _shot(tester, 'mobile-second-live-$look');

      fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'mobile-second-reconnecting-$look');

      fake.setPhase(screen.id, SecondScreenPhase.ended, reason: KdErrorCode.disconnectedByHost);
      fake.remove(screen.id);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'mobile-second-ended-$look');
    }, skip: !canShoot);

    // The screen that is the second screen of a computer ----------------------------------

    testWidgets('the second screen takes the whole screen ($look)', (tester) async {
      for (final (name, size) in [
        ('portrait', _phone),
        ('landscape', _landscape),
        ('tablet', _tabletLandscape),
      ]) {
        // The page itself, in the frame, so that it has the font of the pictures; the app puts
        // it on the screen with the same page.
        final api = FakeSecondScreen();
        final screen = api.connect(name: 'Studio Mac');
        await startSecondShot(
          tester,
          (_) => SecondScreenViewPage(screen: screen),
          fake: api,
          language: language,
          theme: theme,
          size: size,
        );
        await tester.pump(const Duration(milliseconds: 600));
        await _shot(tester, 'mobile-second-view-$name-$look');
        await tester.tap(find.byKey(const ValueKey('second-screen-handle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(tester, 'mobile-second-view-bar-$name-$look');
        api.setPhase(screen.id, SecondScreenPhase.reconnecting);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(tester, 'mobile-second-view-veil-$name-$look');
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: !canShoot);
  }
}
