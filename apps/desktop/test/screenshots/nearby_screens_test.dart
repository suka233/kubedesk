// Renders reference images of Nearby devices on the desktop: the page with the places for the
// second screen and for sharing the keyboard and mouse, the list of devices and its empty state,
// the dialog that sets up a cast (what to show, the options, the cast code), every phase of
// connecting and each reason a cast does not start, the page for receiving with its code and QR
// code, the question about a cast that is offered, the picture of a received cast with its bar,
// and what tells that this computer casts. It only runs when KD_SHOT_DIR names a folder to write
// them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/host/cast_offer_page.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/features/nearby/cast_send_dialog.dart';
import 'package:kubedesk_desktop/features/nearby/cast_sender_panel.dart';
import 'package:kubedesk_desktop/features/nearby/cast_view_page.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/nearby/_cast_fakes.dart';
import '../features/nearby/_nearby_env.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

/// The two looks that the pictures of the odd sizes are drawn in.
final _fewer = [_looks.first, _looks.last];

const _wide = Size(1180, 860);
const _tall = Size(1180, 1000);
const _narrow = Size(700, 1100);

const _tablet = 'tablet';

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, 'desktop-$name');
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

  for (final (look, brightness, locale) in _looks) {
    /// The page, with [cast] behind it.
    Future<FakeCast> pumpPage(
      WidgetTester tester, {
      FakeCast? cast,
      Size size = _wide,
      MockOptions options = const MockOptions.test(
        initialSettings: AppSettings(serverAddress: 'https://example.com'),
      ),
    }) async {
      final env = await NearbyEnv.create(tester, cast: cast, options: options);
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          NearbyPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      return env.cast!;
    }

    Future<void> openDialog(WidgetTester tester, String id) async {
      final target = castTestTargets.firstWhere((t) => t.id == id);
      unawaited(showCastDialog(tester.element(find.byType(NearbyPage)), target: target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> start(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('the page ($look)', (tester) async {
      await pumpPage(tester);
      await _shot(tester, 'nearby-page-$look');
    }, skip: !canShoot);

    testWidgets('the page, narrow ($look)', (tester) async {
      await pumpPage(tester, size: _narrow);
      await _shot(tester, 'nearby-page-narrow-$look');
    }, skip: !canShoot);

    testWidgets('no devices, and still looking ($look)', (tester) async {
      await pumpPage(tester, cast: FakeCast(targetList: const []));
      await _shot(tester, 'nearby-empty-$look');
      await tester.pumpWidget(const SizedBox());
      await pumpPage(tester, cast: FakeCast(searching: true));
      await _shot(tester, 'nearby-searching-$look');
    }, skip: !canShoot);

    testWidgets('casts that run, and one that ended ($look)', (tester) async {
      final fake = await pumpPage(tester);
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      // Stopped while it waits, the attempt ends in an error that nobody here waits for.
      fake.startCast(castTestTargets[1], const CastOptions(source: castTestScreen)).result.ignore();
      fake.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      await _shot(tester, 'nearby-sending-$look');

      await fake.stopSending();
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      final live = fake.goLive();
      await flush(tester);
      live.moveTo(CastSendingPhase.ended, reason: KdErrorCode.disconnectedByHost);
      await flush(tester);
      await _shot(tester, 'nearby-ended-$look');
    }, skip: !canShoot);

    testWidgets('receiving ($look)', (tester) async {
      final fake = await pumpPage(tester);
      fake.publish(receiving: true);
      await flush(tester);
      await _shot(tester, 'nearby-receive-on-$look');

      fake.publish(trusted: true, current: _incoming(control: true));
      await flush(tester);
      await _shot(tester, 'nearby-receive-now-$look');

      fake.publish(code: '271828', qr: 'kubedesk://cast?id=me&code=271828');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'nearby-receive-new-code-$look');
    }, skip: !canShoot);

    testWidgets('receiving, narrow ($look)', (tester) async {
      final fake = await pumpPage(tester, size: _narrow);
      fake.publish(receiving: true);
      await flush(tester);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('cast-code-card')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _shot(tester, 'nearby-receive-on-narrow-$look');
    }, skip: !canShoot);

    testWidgets('the dialog that sets up a cast ($look)', (tester) async {
      await pumpPage(tester, size: _tall);
      await openDialog(tester, _tablet);
      await _shot(tester, 'cast-dialog-form-$look');
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('cast-code-input')),
          matching: find.byType(TextField),
        ),
        '123',
      );
      await tester.pump();
      await start(tester);
      await _shot(tester, 'cast-dialog-code-invalid-$look');
    }, skip: !canShoot);

    testWidgets('the dialog for a trusted device ($look)', (tester) async {
      await pumpPage(tester, size: _tall);
      await openDialog(tester, 'living-room');
      await _shot(tester, 'cast-dialog-trusted-$look');
    }, skip: !canShoot);

    testWidgets('the dialog with screens and windows to pick from ($look)', (tester) async {
      await pumpPage(
        tester,
        size: _tall,
        cast: FakeCast(sourceList: const [castTestScreen, castTestSecondScreen, castTestWindow]),
      );
      await openDialog(tester, 'studio');
      await tester.tap(find.byKey(const ValueKey('cast-source-window-window-1')));
      await tester.pump();
      await _shot(tester, 'cast-dialog-sources-$look');
    }, skip: !canShoot);

    testWidgets('connecting ($look)', (tester) async {
      final fake = await pumpPage(tester, size: _tall);
      await openDialog(tester, _tablet);
      await start(tester);
      await _shot(tester, 'cast-dialog-connecting-$look');

      fake.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      await _shot(tester, 'cast-dialog-waiting-$look');

      fake.goLive();
      await flush(tester);
      await _shot(tester, 'cast-dialog-live-$look');
    }, skip: !canShoot);

    const reasons = [
      ('code-wrong', KdErrorCode.castCodeWrong),
      ('code-expired', KdErrorCode.castCodeExpired),
      ('rejected', KdErrorCode.castRejected),
      ('busy', KdErrorCode.castBusy),
      ('unsupported', KdErrorCode.castUnsupported),
      ('policy', KdErrorCode.castPolicyDenied),
      ('unreachable', KdErrorCode.castUnreachable),
    ];
    testWidgets('every reason a cast does not start ($look)', (tester) async {
      for (final (name, code) in reasons) {
        final fake = await pumpPage(tester, size: _tall);
        await openDialog(tester, _tablet);
        await start(tester);
        fake.fail(code);
        await flush(tester);
        await _shot(tester, 'cast-error-$name-$look');
        await tester.pumpWidget(const SizedBox());
      }
      final fake = await pumpPage(
        tester,
        size: _tall,
        options: const MockOptions.test(
          platform: DevicePlatform.ios,
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );
      await openDialog(tester, _tablet);
      await start(tester);
      fake.fail(KdErrorCode.castUnsupported);
      await flush(tester);
      await _shot(tester, 'cast-error-unsupported-ios-$look');
    }, skip: !canShoot);

    testWidgets('the question about a cast that is offered ($look)', (tester) async {
      Future<void> offerShot(
        String name, {
        bool control = false,
        bool audio = true,
        bool replaces = false,
        double height = 640,
      }) async {
        final env = await NearbyEnv.create(tester, fake: false);
        final cast = env.client.mockCast;
        await cast.setReceiving(true);
        if (replaces) await tester.runAsync(() => cast.simulateOffer().accept());
        final offer = cast.simulateOffer(allowControl: control, withAudio: audio);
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

      await offerShot('cast-offer-first-contact-$look', height: 700);
      await offerShot('cast-offer-control-$look', control: true, audio: false, height: 700);
      await offerShot('cast-offer-replaces-$look', replaces: true, height: 780);
    }, skip: !canShoot);

    testWidgets('a received cast with its bar ($look)', (tester) async {
      Future<void> viewerShot(String name, {bool control = false, bool barAway = false}) async {
        await NearbyEnv.create(tester);
        shotSize(tester, const Size(1100, 700));
        await tester.pumpWidget(
          shotApp(
            WindowScope(
              controls: FakeWindowControls()..fullscreenValue.value = true,
              child: CastViewPage(cast: _incoming(control: control)),
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        if (barAway) await tester.pump(const Duration(seconds: 4));
        await _shot(tester, name);
        await tester.pumpWidget(const SizedBox());
      }

      await viewerShot('cast-viewer-view-only-$look');
      await viewerShot('cast-viewer-control-$look', control: true);
      await viewerShot('cast-viewer-bar-away-$look', barAway: true);
    }, skip: !canShoot);

    testWidgets('what tells that this computer casts ($look)', (tester) async {
      final env = await NearbyEnv.create(tester);
      final fake = env.cast!;
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      shotSize(tester, const Size(1100, 260));
      await tester.pumpWidget(
        shotApp(
          const Align(alignment: Alignment.topCenter, child: HostBanner()),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'cast-sender-bar-$look');

      fake.startCast(castTestTargets[1], const CastOptions(source: castTestSecondScreen));
      fake.goLive();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await _shot(tester, 'cast-sender-bar-many-$look');

      shotSize(tester, const Size(CastSenderPanel.width, 200));
      await tester.pumpWidget(
        shotApp(
          CastSenderPanelPage(hub: CastHub.of(fake)),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      await _shot(tester, 'cast-sender-window-many-$look');

      await fake.stopSending();
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      fake.goLive();
      shotSize(tester, const Size(CastSenderPanel.width, CastSenderPanel.baseHeight));
      await flush(tester);
      await _shot(tester, 'cast-sender-window-$look');
    }, skip: !canShoot);

    testWidgets('the way in from the home page ($look)', (tester) async {
      await NearbyEnv.create(tester);
      shotSize(tester, const Size(1180, 760));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await flush(tester);
      await _shot(tester, 'home-entry-$look');
    }, skip: !canShoot);
  }

  for (final (look, brightness, locale) in _fewer) {
    testWidgets('the home page in a narrow window ($look)', (tester) async {
      await NearbyEnv.create(tester);
      shotSize(tester, const Size(560, 760));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await flush(tester);
      await _shot(tester, 'home-entry-narrow-$look');
    }, skip: !canShoot);

    testWidgets('the page in a narrow window with a long device name ($look)', (tester) async {
      final fake = FakeCast(
        targetList: const [
          CastTarget(
            id: 'long',
            name: 'The conference room display on the third floor of the east wing',
            platform: 'windows',
            reach: CastReach.lan,
            acceptsCasts: true,
            trusted: true,
            online: true,
          ),
          ...castTestTargets,
        ],
      );
      await NearbyEnv.create(tester, cast: fake);
      shotSize(tester, const Size(480, 900));
      await tester.pumpWidget(
        shotApp(
          NearbyPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      await _shot(tester, 'nearby-page-small-$look');
    }, skip: !canShoot);
  }
}
