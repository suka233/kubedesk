// Renders reference images of the screens a cast brings to a phone: the page that asks whether to
// let a device cast here (a device never seen before, one that may operate the picture, one that
// replaces the cast that is showing), the full-screen view of a received cast with its bar in a
// portrait, a landscape and a tablet screen, and the scanner that starts a cast from a QR code.
// It only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/features/nearby/cast_view_page.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';

import '../features/scan/fake_backend.dart';
import '_shot_support.dart';

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

const _phone = Size(390, 844);
const _landscape = Size(844, 390);
const _tabletLandscape = Size(1180, 820);

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, name);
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

  for (final (look, language, theme) in _looks) {
    /// Shows the page that asks about [offer], which [prepare] makes, with the clock set so that
    /// 28 seconds are left; [wait] seconds go by before the picture is taken.
    Future<void> offerShot(
      WidgetTester tester,
      String name, {
      bool control = false,
      bool audio = true,
      bool replaces = false,
      int wait = 0,
      Size size = _phone,
      double textScale = 1,
    }) async {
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
        textScale: textScale,
        prepare: (client) async {
          await client.mockCast.setReceiving(true);
          if (replaces) await client.mockCast.simulateOffer().accept();
          offer = client.mockCast.simulateOffer(allowControl: control, withAudio: audio);
        },
      );
      for (var i = 0; i < wait; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await _shot(tester, name);
      await tester.pumpWidget(const SizedBox());
      await client.mockCast.setReceiving(false);
    }

    testWidgets('the offer of a cast ($look)', (tester) async {
      await offerShot(tester, 'mobile-cast-offer-first-contact-$look');
      await offerShot(
        tester,
        'mobile-cast-offer-control-$look',
        control: true,
        audio: false,
        wait: kFirstContactAllowDelaySeconds,
      );
      await offerShot(
        tester,
        'mobile-cast-offer-replaces-$look',
        replaces: true,
        wait: kFirstContactAllowDelaySeconds,
      );
    }, skip: !canShoot);

    testWidgets('a received cast on a phone ($look)', (tester) async {
      await startCastShot(
        tester,
        (_) => CastViewPage(incoming: _incoming()),
        language: language,
        theme: theme,
      );
      await _shot(tester, 'mobile-cast-viewer-view-only-$look');
      await tester.pump(kCastBarStay);
      await _shot(tester, 'mobile-cast-viewer-bar-away-$look');
      await tester.pumpWidget(const SizedBox());

      await startCastShot(
        tester,
        (_) => CastViewPage(incoming: _incoming(control: true)),
        language: language,
        theme: theme,
      );
      await _shot(tester, 'mobile-cast-viewer-control-$look');
      await tester.pump(kCastBarStay);
    }, skip: !canShoot);
  }

  for (final (look, language, theme) in _looks) {
    testWidgets('the offer of a cast on a small phone in large text ($look)', (tester) async {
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
        size: const Size(320, 640),
        textScale: 1.5,
        prepare: (client) async {
          await client.mockCast.setReceiving(true);
          offer = client.mockCast.simulateOffer(allowControl: true);
        },
      );
      await _shot(tester, 'mobile-cast-offer-small-$look');
      await tester.pumpWidget(const SizedBox());
      await client.mockCast.setReceiving(false);
    }, skip: !canShoot);

    testWidgets('a received cast in landscape and on a tablet ($look)', (tester) async {
      await startCastShot(
        tester,
        (_) => CastViewPage(incoming: _incoming(control: true)),
        language: language,
        theme: theme,
        size: _landscape,
      );
      await _shot(tester, 'mobile-cast-viewer-landscape-$look');
      await tester.pump(kCastBarStay);
      await tester.pumpWidget(const SizedBox());

      await startCastShot(
        tester,
        (_) => CastViewPage(incoming: _incoming()),
        language: language,
        theme: theme,
        size: _tabletLandscape,
      );
      await _shot(tester, 'mobile-cast-viewer-tablet-$look');
      await tester.pump(kCastBarStay);
      await tester.pumpWidget(const SizedBox());

      await startCastShot(
        tester,
        (_) => CastViewPage(incoming: _incoming(control: true)),
        language: language,
        theme: theme,
        size: const Size(320, 640),
        textScale: 1.5,
      );
      await _shot(tester, 'mobile-cast-viewer-small-$look');
      await tester.pump(kCastBarStay);
    }, skip: !canShoot);

    testWidgets('scanning a code to cast ($look)', (tester) async {
      final backend = FakeScannerBackend();
      final fake = await startCastShot(
        tester,
        (_) => ScanPage(intent: ScanIntent.cast, backendFactory: () => backend),
        language: language,
        theme: theme,
      );
      await _shot(tester, 'mobile-cast-scan-$look');
      backend.emit('kubedesk://cast?id=tablet&address=192.0.2.8%3A5000&code=314159');
      await tester.pump(const Duration(milliseconds: 100));
      await _shot(tester, 'mobile-cast-scan-connecting-$look');
      fake.active.single.moveTo(CastSendingPhase.waitingApproval);
      await tester.pump();
      await _shot(tester, 'mobile-cast-scan-waiting-$look');
      fake.fail(KdErrorCode.castCodeExpired);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _shot(tester, 'mobile-cast-scan-error-$look');
    }, skip: !canShoot);
  }
}
