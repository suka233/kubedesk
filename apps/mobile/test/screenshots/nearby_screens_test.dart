// Renders reference images of Nearby devices on a phone and a tablet: the page with the places for
// the second screen and for sharing the keyboard and mouse, the list of devices and its empty
// state, the sheet that sets up a cast (what to show, the options, the cast code), every phase of
// connecting and each reason a cast does not start, the bar that stays on top while casting, and
// the page for receiving with its code and QR code. It only runs when KD_SHOT_DIR names a folder
// to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';

import '../support/cast_fakes.dart';
import '_shot_support.dart';

/// Writes the picture once the animations that the last step started have run.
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
const _tall = Size(390, 1500);
const _landscape = Size(844, 390);
const _small = Size(320, 640);
const _tabletPortrait = Size(820, 1180);
const _tabletLandscape = Size(1180, 820);

const _windows = [
  castTestScreen,
  CastSource(kind: CastSourceKind.window, id: 'w1', name: 'Notes', width: 1024, height: 700),
  CastSource(kind: CastSourceKind.window, id: 'w2', name: 'Browser', width: 1440, height: 900),
];

/// Moves the page so that [finder] is [alignment] of the way down the screen (0 is the top).
Future<void> _scrollTo(WidgetTester tester, Finder finder, {double alignment = 0.0}) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
  await tester.pump();
  // The future ends with the animation, which only runs when frames are pumped.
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

void _live(FakeCast fake, int index) {
  fake.startCast(castTestTargets[index], const CastOptions(source: castTestScreen));
  fake.goLive();
}

Widget _nearby(BuildContext context) => const NearbyPage();

void main() {
  setUpAll(loadShotFonts);

  for (final (look, language, theme) in _looks) {
    Future<FakeCast> start(
      WidgetTester tester, {
      FakeCast? cast,
      Size size = _phone,
      double textScale = 1,
      Widget Function(BuildContext) home = _nearby,
      DevicePlatform platform = DevicePlatform.android,
    }) => startCastShot(
      tester,
      home,
      cast: cast,
      language: language,
      theme: theme,
      size: size,
      textScale: textScale,
      platform: platform,
    );

    testWidgets('the page ($look)', (tester) async {
      await start(tester);
      await _shot(tester, 'mobile-nearby-page-$look');
      await tester.pumpWidget(const SizedBox());
      await start(tester, size: _tall);
      await _shot(tester, 'mobile-nearby-page-full-$look');
    }, skip: !canShoot);

    testWidgets('no devices and still looking ($look)', (tester) async {
      await start(tester, cast: FakeCast(targetList: const []));
      await _shot(tester, 'mobile-nearby-empty-$look');
      await tester.pumpWidget(const SizedBox());
      await start(tester, cast: FakeCast(searching: true));
      await _shot(tester, 'mobile-nearby-searching-$look');
    }, skip: !canShoot);

    testWidgets('setting up a cast ($look)', (tester) async {
      await start(tester);
      await _openSheet(tester, 'living-room');
      await _shot(tester, 'mobile-cast-sheet-trusted-$look');
      await tester.tap(find.byKey(const ValueKey('cast-use-code')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-sheet-trusted-code-$look');
      await tester.pumpWidget(const SizedBox());

      await start(tester);
      await _openSheet(tester, 'tablet');
      await tester.enterText(find.byType(TextField), '314');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-code-typing-$look');
      await tester.enterText(find.byType(TextField), '31');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-code-invalid-$look');
      await tester.pumpWidget(const SizedBox());

      await start(tester, cast: FakeCast(sourceList: _windows));
      await _openSheet(tester, 'tablet');
      await tester.tap(find.text('Notes'));
      await tester.enterText(find.byType(TextField), '314159');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-sheet-choice-$look');
      await tester.pumpWidget(const SizedBox());

      // The option that lets the other side operate says what it risks.
      await start(tester);
      await _openSheet(tester, 'tablet');
      await tester.tap(find.byKey(const ValueKey('cast-option-control')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-sheet-control-$look');
    }, skip: !canShoot);

    testWidgets('connecting ($look)', (tester) async {
      final fake = await start(tester);
      await _openSheet(tester, 'tablet');
      await _start(tester);
      await _shot(tester, 'mobile-cast-connecting-$look');
      fake.active.single.moveTo(CastSendingPhase.waitingApproval);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-waiting-$look');
      fake.goLive();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-live-$look');
      await tester.tap(find.byKey(const ValueKey('cast-done')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-live-page-$look');
      await fake.stopSending();
      await tester.pump();
    }, skip: !canShoot);

    testWidgets('casting to several devices ($look)', (tester) async {
      final fake = await start(tester);
      _live(fake, 0);
      _live(fake, 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-several-$look');
      await fake.stopSending();
      await tester.pumpWidget(const SizedBox());

      final other = await start(tester, home: (_) => const HomePage());
      _live(other, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-bar-home-$look');
      await other.stopSending();
      await tester.pumpWidget(const SizedBox());

      // The other side ended it.
      final ended = await start(tester);
      _live(ended, 0);
      await tester.pump();
      ended.active.single.moveTo(CastSendingPhase.ended, reason: 'remote');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-ended-$look');
    }, skip: !canShoot);

    testWidgets('the home page row of Nearby devices ($look)', (tester) async {
      final fake = await start(tester, home: (_) => const HomePage());
      await _shot(tester, 'mobile-nearby-home-$look');
      fake.publish(receiving: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-nearby-home-receiving-$look');
    }, skip: !canShoot);

    testWidgets('receiving ($look)', (tester) async {
      final fake = await start(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('cast-receive-switch')), alignment: 0.1);
      await _shot(tester, 'mobile-cast-receive-off-$look');
      await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _scrollTo(tester, find.byKey(const ValueKey('cast-receive-switch')), alignment: 0.03);
      await _shot(tester, 'mobile-cast-receive-on-$look');
      await _scrollTo(tester, find.byKey(const ValueKey('cast-trusted-switch')), alignment: 0.6);
      await tester.tap(find.byKey(const ValueKey('cast-trusted-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'mobile-cast-receive-trusted-$look');
      // The code is used up and a new one comes.
      await _scrollTo(tester, find.byKey(const ValueKey('cast-receive-switch')), alignment: 0.03);
      fake.publish(code: '271828', qr: 'kubedesk://cast?id=me&code=271828');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-receive-new-code-$look');
      await tester.pump(const Duration(seconds: 4));
    }, skip: !canShoot);

    testWidgets('receiving a cast now ($look)', (tester) async {
      final fake = FakeCast()..publish(receiving: true);
      await start(tester, cast: fake);
      final session = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'in-1',
        peerId: 'studio-laptop',
        peerName: 'Studio Laptop',
      );
      addTearDown(session.close);
      fake.publish(
        current: IncomingCast(
          sessionId: 'in-1',
          fromId: 'studio-laptop',
          fromName: 'Studio Laptop',
          sourceName: 'Main Display',
          controlAllowed: true,
          session: session,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-receiving-now-$look');
    }, skip: !canShoot);
  }

  for (final (look, language, theme) in _looks) {
    Future<FakeCast> start(
      WidgetTester tester, {
      FakeCast? cast,
      Size size = _phone,
      double textScale = 1,
      DevicePlatform platform = DevicePlatform.android,
    }) => startCastShot(
      tester,
      _nearby,
      cast: cast,
      language: language,
      theme: theme,
      size: size,
      textScale: textScale,
      platform: platform,
    );

    for (final (code, name) in [
      (KdErrorCode.castCodeWrong, 'code-wrong'),
      (KdErrorCode.castCodeExpired, 'code-expired'),
      (KdErrorCode.castRejected, 'rejected'),
      (KdErrorCode.castBusy, 'busy'),
      (KdErrorCode.castUnsupported, 'unsupported'),
      (KdErrorCode.castPolicyDenied, 'policy'),
      (KdErrorCode.castUnreachable, 'unreachable'),
      ('something_else', 'unknown'),
    ]) {
      testWidgets('error $name ($look)', (tester) async {
        final fake = await start(tester);
        await _openSheet(tester, 'tablet');
        await tester.enterText(find.byType(TextField), '314159');
        await _start(tester);
        fake.fail(code);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(tester, 'mobile-cast-error-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('error unsupported on an iPhone ($look)', (tester) async {
      final fake = await start(tester, platform: DevicePlatform.ios);
      await _openSheet(tester, 'living-room');
      await _start(tester);
      fake.fail(KdErrorCode.castUnsupported);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-cast-error-unsupported-ios-$look');
    }, skip: !canShoot);

    testWidgets('landscape and tablets ($look)', (tester) async {
      final fake = await start(tester, size: _landscape);
      await _shot(tester, 'mobile-nearby-landscape-$look');
      await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _scrollTo(tester, find.byKey(const ValueKey('cast-receive-switch')), alignment: 0.03);
      await _shot(tester, 'mobile-cast-receive-landscape-$look');
      await tester.pumpWidget(const SizedBox());

      final tablet = FakeCast()..publish(receiving: true);
      await start(tester, cast: tablet, size: _tabletPortrait);
      _live(tablet, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-nearby-tablet-portrait-$look');
      await tablet.stopSending();
      await tester.pumpWidget(const SizedBox());

      final wide = FakeCast()..publish(receiving: true);
      await start(tester, cast: wide, size: _tabletLandscape);
      await _shot(tester, 'mobile-nearby-tablet-landscape-$look');
      expect(fake.active, isEmpty);
    }, skip: !canShoot);

    testWidgets('a small phone with large text ($look)', (tester) async {
      final fake = await start(tester, size: _small, textScale: 1.6);
      _live(fake, 0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _shot(tester, 'mobile-nearby-small-$look');
      await _openSheet(tester, 'tablet');
      await _shot(tester, 'mobile-cast-sheet-small-$look');
      await fake.stopSending();
    }, skip: !canShoot);
  }
}
