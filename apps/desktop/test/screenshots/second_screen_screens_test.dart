// Renders reference images of second screens on the desktop: the card of the Nearby devices
// page (a computer that can host, and each reason it cannot), the dialog that makes another
// device a second screen (side, code, every phase, the reasons it fails), the second screens that
// are set up, the dialog that makes this computer the second screen of another one, the picture
// of a second screen with its way out and its veil, and the switch in the display menu of a
// session. It only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font
// with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_card.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_dialogs.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_view_page.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/nearby/_cast_fakes.dart';
import '../features/nearby/_nearby_env.dart';
import '../features/nearby/_second_fakes.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

const _card = Size(1180, 640);
const _cardTall = Size(1180, 900);
const _tablet = 'tablet';

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, 'desktop-second-$name');
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, brightness, locale) in _looks) {
    /// The card in a page-like frame, with [second] behind it.
    Future<FakeSecondScreen> pumpCard(
      WidgetTester tester, {
      FakeSecondScreen? second,
      Size size = _card,
      bool wide = true,
    }) async {
      final fake = second ?? FakeSecondScreen();
      await NearbyEnv.create(tester, second: fake);
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          Padding(
            padding: const EdgeInsets.all(24),
            child: Align(
              alignment: Alignment.topCenter,
              child: SingleChildScrollView(child: SecondScreenFeatureCard(wide: wide)),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flush(tester);
      return fake;
    }

    Future<void> openUse(WidgetTester tester, String id) async {
      final target = castTestTargets.firstWhere((t) => t.id == id);
      unawaited(showUseAsSecondScreenDialog(tester.element(find.byType(Scaffold)), target: target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('the card ($look)', (tester) async {
      await pumpCard(tester);
      await _shot(tester, 'card-$look');
    }, skip: !canShoot);

    testWidgets('the card on a narrow window ($look)', (tester) async {
      await pumpCard(tester, size: const Size(520, 1000), wide: false);
      await _shot(tester, 'card-narrow-$look');
    }, skip: !canShoot);

    testWidgets('why this computer cannot host ($look)', (tester) async {
      for (final reason in [
        'noDriver',
        'osTooOld',
        'disabledInSettings',
        'unsupportedPlatform',
        'policyDenied',
      ]) {
        await pumpCard(
          tester,
          second: FakeSecondScreen(
            support: SecondScreenHostSupport(supported: false, reason: reason),
          ),
          size: const Size(1180, 520),
        );
        await _shot(tester, 'host-$reason-$look');
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: !canShoot);

    testWidgets('second screens that are set up ($look)', (tester) async {
      final fake = await pumpCard(tester, size: _cardTall);
      fake.useAsSecondScreen(castTestTargets[1], side: SecondScreenSide.left);
      final host = fake.connect();
      fake.becomeSecondScreen(const ConnectRequest(peerId: 'studio-mac'));
      final display = fake.connect(name: 'Studio Mac', side: SecondScreenSide.top);
      await flush(tester);
      await _shot(tester, 'list-live-$look');

      fake.setPhase(display.id, SecondScreenPhase.reconnecting);
      await flush(tester);
      await _shot(tester, 'list-reconnecting-$look');

      fake.setPhase(host.id, SecondScreenPhase.ended, reason: KdErrorCode.disconnectedByHost);
      fake.remove(host.id);
      await flush(tester);
      await _shot(tester, 'list-ended-$look');
    }, skip: !canShoot);

    testWidgets('making a device a second screen ($look)', (tester) async {
      final fake = await pumpCard(tester, size: _cardTall);
      await openUse(tester, _tablet);
      await _shot(tester, 'use-form-$look');

      await tester.tap(find.byKey(const ValueKey('side-top')));
      await tester.enterText(
        find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)),
        '24',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      await _shot(tester, 'use-code-invalid-$look');

      await tester.enterText(
        find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)),
        '246810',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'use-connecting-$look');

      fake.stage(SessionStateKind.waitingApproval);
      fake.connect();
      fake.setPhase(fake.current.single.id, SecondScreenPhase.live);
      await flush(tester);
      await _shot(tester, 'use-live-$look');
    }, skip: !canShoot);

    testWidgets('the dialog when the second screen ends under it ($look)', (tester) async {
      final fake = await pumpCard(tester, size: _cardTall);
      await openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      final session = fake.connect();
      await flush(tester);
      await tester.pumpAndSettle();
      await _shot(tester, 'use-live-before-end-$look');

      fake.setPhase(session.id, SecondScreenPhase.ended, reason: KdErrorCode.disconnectedByHost);
      fake.remove(session.id);
      await flush(tester);
      await tester.pumpAndSettle();
      await _shot(tester, 'use-live-ended-$look');
    }, skip: !canShoot);

    testWidgets('a trusted device, and the waiting for it ($look)', (tester) async {
      await pumpCard(tester, size: _cardTall);
      await openUse(tester, 'living-room');
      await _shot(tester, 'use-trusted-$look');
    }, skip: !canShoot);

    testWidgets('what goes wrong ($look)', (tester) async {
      for (final (name, code) in [
        ('code-wrong', KdErrorCode.castCodeWrong),
        ('no-driver', KdErrorCode.secondScreenNoDriver),
        ('disabled', KdErrorCode.secondScreenDisabled),
        ('rejected', KdErrorCode.secondScreenRejected),
        ('busy', KdErrorCode.secondScreenBusy),
      ]) {
        final fake = await pumpCard(tester, size: _cardTall);
        await openUse(tester, _tablet);
        await tester.tap(find.byKey(const ValueKey('second-use-start')));
        await flush(tester);
        fake.fail(code);
        await flush(tester);
        await _shot(tester, 'use-error-$name-$look');
        await tester.pumpWidget(const SizedBox());
      }
    }, skip: !canShoot);

    testWidgets('being the second screen of a computer ($look)', (tester) async {
      final fake = await pumpCard(tester, size: const Size(1180, 1000));
      unawaited(showBecomeSecondScreenDialog(tester.element(find.byType(Scaffold))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Studio workstation'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('side-left')));
      await tester.pump();
      await _shot(tester, 'become-form-$look');

      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'become-connecting-$look');

      fake.stage(SessionStateKind.waitingApproval);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'become-waiting-$look');

      fake.fail(KdErrorCode.wrongPassword);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'become-error-$look');
    }, skip: !canShoot);

    testWidgets('the picture of a second screen ($look)', (tester) async {
      Future<(FakeSecondScreen, SecondScreenSession)> pump() async {
        final fake = FakeSecondScreen();
        await NearbyEnv.create(tester, second: fake);
        fake.becomeSecondScreen(const ConnectRequest(peerId: 'studio-mac'));
        final screen = fake.connect(name: 'Studio Mac');
        shotSize(tester, const Size(1100, 700));
        await tester.pumpWidget(
          shotApp(
            SecondScreenViewPage(screen: screen),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        return (fake, screen);
      }

      var (fake, screen) = await pump();
      await _shot(tester, 'viewer-$look');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('second-viewer-exit'))));
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'viewer-exit-$look');
      await mouse.removePointer();

      fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
      await flush(tester);
      await _shot(tester, 'viewer-reconnecting-$look');
      await tester.pumpWidget(const SizedBox());

      (fake, screen) = await pump();
      fake.setPhase(screen.id, SecondScreenPhase.ended);
      await flush(tester);
      await _shot(tester, 'viewer-ended-$look');
    }, skip: !canShoot);

    testWidgets('the switch in the display menu of a session ($look)', (tester) async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          platform: DevicePlatform.macos,
          remoteVirtualDisplays: true,
        ),
      );
      final s = MockRemoteSession(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'shot-1',
        peerId: '482 113 906',
        peerName: locale.languageCode == 'zh' ? '设计部的 MacBook' : 'Design MacBook',
        peerPlatform: DevicePlatform.macos,
      )..configureSecondScreen(client.mockSecondScreen);
      s.simulatePermissions({SessionPermission.view, SessionPermission.input});
      addTearDown(s.close);
      await NearbyEnv.create(tester);
      shotSize(tester, const Size(1400, 760));
      tester.view.display.size = const Size(3024, 1964);
      await tester.pumpWidget(
        shotApp(
          WindowScope(
            controls: FakeWindowControls(),
            child: SessionPage(session: s),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump();
      await _shot(tester, 'menu-off-$look');

      await tester.tap(find.byKey(const ValueKey('peer-second-screen-side')));
      await tester.pumpAndSettle();
      await _shot(tester, 'menu-side-$look');
    }, skip: !canShoot);
  }
}
