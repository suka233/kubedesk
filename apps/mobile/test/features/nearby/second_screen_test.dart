import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';
import 'package:kubedesk_mobile/features/nearby/second_screen_sheet.dart';
import 'package:kubedesk_mobile/features/nearby/second_screen_view_page.dart';

import '../../support/harness.dart';
import '../../support/presentation_calls.dart';
import '../../support/second_screen_fakes.dart';

final _view = find.byKey(const ValueKey('second-screen-view'));
final _veil = find.byKey(const ValueKey('second-screen-veil'));

double _barOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('second-screen-bar')),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .opacity;

Future<FakeSecondScreen> _open(
  WidgetTester tester, {
  FakeSecondScreen? fake,
  Size size = kPhone,
  double textScale = 1,
}) async {
  final api = fake ?? FakeSecondScreen();
  addTearDown(api.dispose);
  await pumpMobileApp(
    tester,
    const NearbyPage(),
    size: size,
    textScale: textScale,
    createClient: (options) => FakeSecondScreenClient(api, options: options),
  );
  return api;
}

Future<void> _show(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

Future<void> _openSheet(WidgetTester tester) async {
  await _show(tester, find.byKey(const ValueKey('second-open')));
  await tester.tap(find.byKey(const ValueKey('second-open')));
  await tester.pumpAndSettle();
}

/// The steps have a spinner that never rests, so time is moved by hand.
Future<void> _step(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _side(WidgetTester tester, String side) async {
  final slot = find.byKey(ValueKey('side-$side'));
  await tester.ensureVisible(slot);
  await tester.pumpAndSettle();
  await tester.tap(slot);
  await tester.pump();
}

Future<void> _connect(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('second-connect')));
  await tester.tap(find.byKey(const ValueKey('second-connect')));
  await _step(tester);
}

String _phase(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('second-phase'))).data!;

void main() {
  group('the card', () {
    testWidgets('says that a phone is only the second screen of a computer', (tester) async {
      await _open(tester);
      await _show(tester, find.byKey(const ValueKey('nearby-second-screen')));
      expect(find.byKey(const ValueKey('second-needs-host')), findsOneWidget);
      expect(find.text('This device can only be a second screen'), findsOneWidget);
      expect(
        find.textContaining('Phones and tablets can only be the second screen of a computer'),
        findsOneWidget,
      );
      expect(find.text('Connect to a computer…'), findsOneWidget);
      // It is not a placeholder any more.
      expect(find.text('Coming soon'), findsNothing);
    });

    testWidgets('follows what the system says about hosting', (tester) async {
      final fake = await _open(tester);
      await _show(tester, find.byKey(const ValueKey('nearby-second-screen')));
      expect(find.byKey(const ValueKey('second-needs-host')), findsOneWidget);
      fake.simulateSupport(null);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('second-needs-host')), findsNothing);
    });

    testWidgets('the keyboard and mouse card says that this is done on a computer', (tester) async {
      await _open(tester);
      await _show(tester, find.byKey(const ValueKey('nearby-keyboard')));
      expect(find.text('Desktop only'), findsOneWidget);
      expect(
        find.text(
          'Keyboard and mouse sharing is only available on Windows and Mac computers. '
          'Open Nearby devices on a computer to set it up.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('both read in Chinese', (tester) async {
      final api = FakeSecondScreen();
      addTearDown(api.dispose);
      await pumpMobileApp(
        tester,
        const NearbyPage(),
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        createClient: (options) => FakeSecondScreenClient(api, options: options),
      );
      await _show(tester, find.byKey(const ValueKey('nearby-keyboard')));
      expect(find.text('仅桌面端可用'), findsOneWidget);
      expect(find.textContaining('键鼠跨屏只能在 Windows 和 Mac 电脑上设置'), findsOneWidget);
      await _show(tester, find.byKey(const ValueKey('second-needs-host')));
      expect(find.text('这台设备只能当副屏'), findsOneWidget);
      expect(find.text('连接一台电脑…'), findsOneWidget);
    });
  });

  group('becoming the second screen of a computer', () {
    testWidgets('lists the computers on the network, and connects to the one picked', (
      tester,
    ) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      expect(find.text('Be the second screen of a computer'), findsOneWidget);
      expect(find.text('Found on this network'), findsOneWidget);
      expect(find.text('Example desktop'), findsOneWidget);
      expect(find.text('Studio workstation'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('second-host-192.0.2.24:5000')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('second-password')), 'open sesame');
      await _side(tester, 'bottom');
      await _connect(tester);

      final started = fake.started.single;
      expect(started.request.peerId, '192.0.2.24:5000');
      expect(started.request.path, ConnectPath.direct);
      expect(started.request.password, 'open sesame');
      expect(started.side, SecondScreenSide.bottom);
      expect(_phase(tester), 'Connecting to Studio workstation…');

      fake.stage(SessionStateKind.waitingApproval);
      await _step(tester);
      expect(_phase(tester), 'Waiting for Studio workstation to accept…');
      expect(find.text('Ask them to tap Allow on their screen.'), findsOneWidget);

      fake.connect(name: 'Studio workstation', side: SecondScreenSide.bottom);
      await tester.pumpAndSettle();
      // The sheet is gone; the second screen is in the list.
      expect(find.byKey(const ValueKey('second-connect')), findsNothing);
      await _show(tester, find.byKey(const ValueKey('nearby-second-screen')));
      expect(find.text('This device is a second screen of Studio workstation'), findsOneWidget);
      expect(find.textContaining('In use · Below · 2560 × 1440'), findsOneWidget);
    });

    testWidgets('takes an ID that was typed, and asks for one when there is none', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('second-connect')));
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await tester.pumpAndSettle();
      expect(find.text('Pick a computer or type its ID.'), findsOneWidget);
      expect(fake.started, isEmpty);

      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await _connect(tester);
      expect(fake.started.single.request.peerId, '482 113 906');
      expect(fake.started.single.request.path, ConnectPath.auto);
      expect(fake.started.single.request.password, isNull);
      expect(fake.started.single.side, SecondScreenSide.right);
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('lists the devices of the account that are computers and on', (tester) async {
      await _open(tester);
      await _openSheet(tester);
      expect(
        find.descendant(of: find.byType(SecondScreenSheet), matching: find.text('Your devices')),
        findsOneWidget,
      );
    });

    testWidgets('the side the computer had last time is the one that starts out chosen', (
      tester,
    ) async {
      final fake = FakeSecondScreen()..preferred['7d1c 94ab 03e6 5f28'] = SecondScreenSide.left;
      await _open(tester, fake: fake);
      await _openSheet(tester);
      await tester.tap(find.byKey(const ValueKey('second-host-192.0.2.24:5000')));
      await tester.pumpAndSettle();
      await _connect(tester);
      expect(fake.started.single.side, SecondScreenSide.left);
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('a side that was chosen is not taken back for the one that was saved', (
      tester,
    ) async {
      final fake = FakeSecondScreen()..preferred['7d1c 94ab 03e6 5f28'] = SecondScreenSide.left;
      await _open(tester, fake: fake);
      await _openSheet(tester);
      await _side(tester, 'top');
      final host = find.byKey(const ValueKey('second-host-192.0.2.24:5000'));
      await tester.ensureVisible(host);
      await tester.pumpAndSettle();
      await tester.tap(host);
      await tester.pumpAndSettle();
      await _connect(tester);
      expect(fake.started.single.side, SecondScreenSide.top);
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('shows the code that the computer shows too, while it is asked to allow', (
      tester,
    ) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
      await _connect(tester);
      fake.stage(SessionStateKind.authenticating);
      await _step(tester);
      expect(find.byKey(const ValueKey('second-sas')), findsNothing);

      fake.stage(SessionStateKind.waitingApproval);
      fake.sas('271828');
      await _step(tester);
      expect(tester.widget<Text>(find.byKey(const ValueKey('safety-code'))).data, '271  828');
      expect(find.text('Security code'), findsWidgets);
      expect(
        find.text('Ask office-pc to check that its screen shows the same code before it allows.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('a connection that needs no allowing shows no code', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
      await _connect(tester);
      fake.stage(SessionStateKind.waitingApproval);
      await _step(tester);
      expect(_phase(tester), 'Waiting for office-pc to accept…');
      expect(find.byKey(const ValueKey('second-sas')), findsNothing);
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('Cancel while it connects gives up and goes back to the form', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
      await _connect(tester);
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
      expect(fake.cancelled, 1);
      expect(find.byKey(const ValueKey('second-connect')), findsOneWidget);
      // What was typed is still there.
      expect(find.text('office-pc'), findsOneWidget);
    });

    const failures = <String, (String, bool)>{
      KdErrorCode.secondScreenNoDriver: ('No virtual display driver', false),
      KdErrorCode.secondScreenDisabled: ('Virtual displays are turned off', true),
      KdErrorCode.secondScreenPolicyDenied: ('Second screens are turned off by policy', false),
      KdErrorCode.secondScreenBusy: ('Already in use', true),
      KdErrorCode.secondScreenDisplayFailed: ("Couldn't add a virtual display", true),
      KdErrorCode.secondScreenRejected: ('The other side declined', true),
      KdErrorCode.secondScreenUnsupported: ('Second screens are not supported here', false),
      KdErrorCode.nearAppClosed: ("KubeDesk isn't open on the other computer", true),
      KdErrorCode.wrongPassword: ('', true),
      KdErrorCode.offline: ('', true),
    };
    for (final entry in failures.entries) {
      testWidgets('${entry.key} is told, with ${entry.value.$2 ? 'a' : 'no'} way to try again', (
        tester,
      ) async {
        final fake = await _open(tester);
        await _openSheet(tester);
        await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
        await _connect(tester);
        fake.fail(entry.key);
        await _step(tester);
        final title = tester.widget<Text>(find.byKey(const ValueKey('second-error-title'))).data!;
        expect(title, isNotEmpty);
        if (entry.value.$1.isNotEmpty) expect(title, entry.value.$1);
        expect(
          find.byKey(const ValueKey('second-retry')),
          entry.value.$2 ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(const ValueKey('second-close')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('second-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('second-close')), findsNothing);
      });
    }

    testWidgets('Try again goes back to the form with what was entered', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), 'office-pc');
      await tester.enterText(find.byKey(const ValueKey('second-password')), 'wrong');
      await _connect(tester);
      fake.fail(KdErrorCode.wrongPassword);
      await _step(tester);
      await tester.tap(find.byKey(const ValueKey('second-retry')));
      await _step(tester);
      expect(find.text('office-pc'), findsOneWidget);
      await _connect(tester);
      expect(fake.started, hasLength(2));
      await tester.tap(find.byKey(const ValueKey('second-cancel')));
      await tester.pumpAndSettle();
    });
  });

  group('the second screens that are set up', () {
    Future<(FakeSecondScreen, SecondScreenSession)> live(WidgetTester tester) async {
      final fake = await _open(tester);
      final screen = fake.connect();
      await tester.pumpAndSettle();
      await _show(tester, find.byKey(const ValueKey('nearby-second-screen')));
      return (fake, screen);
    }

    testWidgets('each tells its phase', (tester) async {
      final (fake, screen) = await live(tester);
      expect(find.textContaining('In use'), findsOneWidget);
      fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Reconnecting…'), findsOneWidget);
      fake.setPhase(screen.id, SecondScreenPhase.live);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('In use'), findsOneWidget);
    });

    testWidgets('one that waits to be allowed shows its code in the list, until it is live', (
      tester,
    ) async {
      final fake = await _open(tester);
      final waiting = fake.waitForApproval(sas: '314159');
      await tester.pump();
      await tester.pump();
      // The row has a spinner that never rests, so time is moved by hand.
      await tester.ensureVisible(find.byKey(const ValueKey('nearby-second-screen')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(ValueKey('second-sas-${waiting.id}')), findsOneWidget);
      expect(find.text('314  159'), findsOneWidget);
      expect(find.textContaining('Waiting for the other side to accept'), findsOneWidget);
      // It has no picture yet, so it does not take the screen.
      expect(find.byKey(const ValueKey('second-screen-view')), findsNothing);

      fake.connect();
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('second-sas-${waiting.id}')), findsNothing);
      expect(find.byKey(const ValueKey('second-screen-view')), findsNothing);
    });

    testWidgets('says the refresh rate after the size when the computer reports it', (
      tester,
    ) async {
      final fake = await _open(tester);
      fake.connect(width: 2732, height: 2048, refreshHz: 120);
      await tester.pumpAndSettle();
      await _show(tester, find.byKey(const ValueKey('nearby-second-screen')));
      expect(
        find.textContaining('Right · 2732 × 2048 · 120 Hz'),
        findsOneWidget,
      );
    });

    testWidgets('has no rate where the computer does not say one', (tester) async {
      final (_, _) = await live(tester);
      expect(find.textContaining('2560 × 1440'), findsOneWidget);
      expect(find.textContaining(' Hz'), findsNothing);
    });

    testWidgets('Stop reports that the second screen ended here', (tester) async {
      final (fake, screen) = await live(tester);
      await tester.tap(find.byKey(ValueKey('second-stop-${screen.id}')));
      await tester.pumpAndSettle();
      expect(fake.current, isEmpty);
      expect(find.textContaining('This device is a second screen of'), findsNothing);
      expect(find.textContaining('You stopped the second screen.'), findsOneWidget);
    });

    testWidgets('one that the other side ended is told, until the note is dismissed', (
      tester,
    ) async {
      final (fake, screen) = await live(tester);
      fake.setPhase(screen.id, SecondScreenPhase.ended, reason: KdErrorCode.disconnectedByHost);
      fake.remove(screen.id);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('second-end-note')), findsOneWidget);
      expect(find.text('Studio Mac: The other device ended the second screen.'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('second-end-note')), findsNothing);
    });
  });

  group('the screen that fills this one', () {
    late PresentationCalls presentation;

    setUp(() => presentation = recordPresentation());

    Future<FakeSecondScreen> gate(WidgetTester tester, {Size size = kPhone}) async {
      final api = FakeSecondScreen();
      addTearDown(api.dispose);
      await pumpMobileApp(
        tester,
        Builder(builder: (_) => HomeGate(secondScreens: api)),
        size: size,
        createClient: (options) => FakeSecondScreenClient(api, options: options),
      );
      return api;
    }

    testWidgets('opens when the second screen is up, with nothing but a handle', (tester) async {
      final fake = await gate(tester);
      expect(_view, findsNothing);
      final screen = fake.connect();
      await tester.pumpAndSettle();
      expect(_view, findsOneWidget);
      expect(find.byKey(const ValueKey('second-screen-handle')), findsOneWidget);
      expect(_barOpacity(tester), 0);
      // Low-latency presentation, with the screen kept on.
      expect(presentation.calls.last, (lowLatency: true, keepAwake: true));

      // It goes when the second screen does, and the window is put back as it was.
      fake.remove(screen.id);
      await tester.pumpAndSettle();
      expect(_view, findsNothing);
      expect(presentation.calls.last, (lowLatency: false, keepAwake: false));
    });

    testWidgets('a tap on the handle brings up the way out, which goes by itself', (tester) async {
      final fake = await gate(tester);
      fake.connect();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('second-screen-handle')));
      await tester.pumpAndSettle();
      expect(find.text('Second screen of Studio Mac'), findsOneWidget);
      expect(_barOpacity(tester), 1);
      await tester.pump(kSecondScreenBarStay + const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(_barOpacity(tester), 0);
    });

    testWidgets('Leave ends the second screen and closes the page', (tester) async {
      final fake = await gate(tester);
      fake.connect();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('second-screen-handle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('second-screen-leave')));
      await tester.pumpAndSettle();
      expect(fake.current, isEmpty);
      expect(_view, findsNothing);
    });

    testWidgets('Back leaves it too, without a question', (tester) async {
      final fake = await gate(tester);
      fake.connect();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(fake.current, isEmpty);
      expect(_view, findsNothing);
    });

    testWidgets('a veil says that the connection comes back, and is gone when it has', (
      tester,
    ) async {
      final fake = await gate(tester);
      final screen = fake.connect();
      await tester.pumpAndSettle();
      expect(_veil, findsNothing);

      fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_veil, findsOneWidget);
      expect(find.text('Reconnecting to Studio Mac…'), findsOneWidget);
      expect(find.textContaining('The extra screen stays open for a short while'), findsOneWidget);
      // The handle is still there, over the veil.
      expect(find.byKey(const ValueKey('second-screen-handle')), findsOneWidget);

      fake.setPhase(screen.id, SecondScreenPhase.live);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_veil, findsNothing);
    });

    testWidgets('fits a phone on its side, a tablet and a small phone', (tester) async {
      for (final size in [kPhoneLandscape, const Size(820, 1180), kSmallPhone]) {
        final fake = await gate(tester, size: size);
        final screen = fake.connect();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('second-screen-handle')));
        await tester.pumpAndSettle();
        fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(_veil, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('the sheet and the card fit a small phone with large text', (tester) async {
    await _open(tester, size: kSmallPhone, textScale: 1.6);
    await _openSheet(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pieces of the picker are there for a reader of the screen', (tester) async {
    final handle = tester.ensureSemantics();
    await _open(tester);
    await _openSheet(tester);
    await tester.ensureVisible(find.byType(KdSidePicker));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('Left')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Right')), findsOneWidget);
    handle.dispose();
  });
}
