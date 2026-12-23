import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/hid_keys.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';

String hex(int usage) => '0x${usage.toRadixString(16)}';

/// The centre of the picture on a 390 x 844 phone: remote (960, 540).
const centre = Offset(195, 422);

Future<MockRemoteSession> pumpSession(
  WidgetTester tester, {
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  double textScale = 1,
  bool coach = false,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  MobilePrefs? prefs,
}) async {
  prefs ??= MobilePrefs();
  await prefs.setTouchMode(mode);
  if (coach) resetSessionCoach();
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 's1',
    peerId: 'office-pc',
    peerName: 'Office PC',
  );
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    size: size,
    textScale: textScale,
    prefs: prefs,
    settings: settings,
  );
  // A previous test may have left the hint on screen.
  if (!coach && find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  return session;
}

/// What the remote side received, without the release-all calls the page
/// sends whenever it lets go of the keys.
List<String> inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

Future<void> tapAt(WidgetTester tester, Offset p) async {
  final g = await tester.startGesture(p);
  await tester.pump(const Duration(milliseconds: 60));
  await g.up();
  await tester.pump();
}

/// Scrolls the sheet's list until [item] is on screen.
Future<void> scrollTo(WidgetTester tester, Finder item) async {
  await tester.dragUntilVisible(item, find.byType(ListView).first, const Offset(0, -80));
  await tester.pumpAndSettle();
}

class _DelayedCloseSession extends MockRemoteSession {
  _DelayedCloseSession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'device-one',
        peerName: 'Office PC',
      );

  final closeGate = Completer<void>();
  int closeCalls = 0;

  @override
  Future<void> close() async {
    closeCalls++;
    try {
      await closeGate.future;
    } finally {
      await super.close();
    }
  }
}

const _homeKey = ValueKey('home');

Future<void> _pushSession(WidgetTester tester, RemoteSession session) async {
  skipSessionCoach();
  await pumpMobileApp(tester, const Scaffold(key: _homeKey));
  unawaited(AppRoutes.openSession(tester.element(find.byKey(_homeKey)), session));
  await tester.pumpAndSettle();
}

// Wait for route animations while the reconnect indicator keeps animating.
Future<void> _pumpRouteTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  setUp(resetSessionCoach);

  group('touchpad mode on the page', () {
    testWidgets('a tap is a left click', (tester) async {
      final s = await pumpSession(tester);
      await tapAt(tester, centre);
      expect(inputs(s), ['button left down', 'button left up']);
    });

    testWidgets('two fingers: a tap fits the picture and is no right click', (tester) async {
      final s = await pumpSession(tester);
      // Pinch in first, so that there is something to fit.
      final p = await tester.startGesture(centre - const Offset(30, 0), pointer: 3);
      final q = await tester.startGesture(centre + const Offset(30, 0), pointer: 4);
      await p.moveBy(const Offset(-40, 0));
      await q.moveBy(const Offset(40, 0));
      await p.up();
      await q.up();
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsOneWidget);
      final a = await tester.startGesture(centre - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(centre + const Offset(30, 0), pointer: 2);
      await tester.pump(const Duration(milliseconds: 80));
      await a.up();
      await b.up();
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsNothing);
      expect(inputs(s), isEmpty);
    });

    testWidgets('long press, then lifting without a slide, is a right click', (tester) async {
      final s = await pumpSession(tester);
      final g = await tester.startGesture(centre);
      await tester.pump(const Duration(milliseconds: 400));
      await g.up();
      await tester.pump();
      expect(inputs(s), ['button right down', 'button right up']);
    });

    testWidgets('a stroke moves the remote pointer relatively', (tester) async {
      final s = await pumpSession(tester);
      final g = await tester.startGesture(centre);
      await g.moveBy(const Offset(0, 40));
      await g.up();
      await tester.pump();
      final moves = inputs(s).where((l) => l.startsWith('move')).toList();
      expect(moves, isNotEmpty);
      expect(s.debugMousePosition.dy, greaterThan(540));
      expect(inputs(s).any((l) => l.startsWith('button')), isFalse);
    });

    testWidgets('long press then slide drags with the left button', (tester) async {
      final s = await pumpSession(tester);
      final g = await tester.startGesture(centre);
      await tester.pump(const Duration(milliseconds: 400));
      await g.moveBy(const Offset(30, 0));
      await g.up();
      await tester.pump();
      final log = inputs(s);
      expect(log.first, 'button left down');
      expect(log.last, 'button left up');
      expect(log.where((l) => l.startsWith('move')), isNotEmpty);
    });

    testWidgets('two-finger slide moves the picture and scrolls nothing', (tester) async {
      final s = await pumpSession(tester);
      final a = await tester.startGesture(centre - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(centre + const Offset(30, 0), pointer: 2);
      await a.moveBy(const Offset(0, 30));
      await b.moveBy(const Offset(0, 30));
      await a.up();
      await b.up();
      await tester.pump();
      expect(inputs(s), isEmpty);
      expect(find.byTooltip('Fit to screen'), findsOneWidget, reason: 'the picture was moved');
    });

    testWidgets('a pinch zooms and sends no mouse input; fit comes back from the toolbar', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      expect(find.byTooltip('Fit to screen'), findsNothing);
      final a = await tester.startGesture(centre - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(centre + const Offset(30, 0), pointer: 2);
      await a.moveBy(const Offset(-40, 0));
      await b.moveBy(const Offset(40, 0));
      await a.up();
      await b.up();
      await tester.pump();
      expect(inputs(s), isEmpty);
      expect(find.byTooltip('Fit to screen'), findsOneWidget);
      await tester.tap(find.byTooltip('Fit to screen'));
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsNothing);
    });
  });

  group('direct touch on the page', () {
    testWidgets('a tap clicks where the finger is', (tester) async {
      final s = await pumpSession(tester, mode: TouchMode.direct);
      await tapAt(tester, centre);
      expect(inputs(s).first, startsWith('move 960.0,5'));
      expect(inputs(s).sublist(1), ['button left down', 'button left up']);
    });

    testWidgets('a tap above the picture (letterbox) does nothing', (tester) async {
      final s = await pumpSession(tester, mode: TouchMode.direct);
      await tapAt(tester, const Offset(195, 100));
      expect(inputs(s), isEmpty);
    });
  });

  group('toolbar', () {
    testWidgets('the mode button offers the two modes; the choice is saved and said', (
      tester,
    ) async {
      await pumpSession(tester, mode: TouchMode.touchpad);
      expect(MobilePrefs.instance.touchMode, TouchMode.touchpad);
      await tester.tap(find.byTooltip('Touch mode: Touchpad mode. Tap to change.'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('touch-mode-touchpad')), findsOneWidget);
      expect(find.byKey(const ValueKey('touch-mode-direct')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('touch-mode-direct')));
      await tester.pumpAndSettle();
      expect(MobilePrefs.instance.touchMode, TouchMode.direct);
      expect(find.text('Direct tap'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Direct tap'), findsNothing);
      expect(find.byTooltip('Touch mode: Direct tap. Tap to change.'), findsOneWidget);
    });

    testWidgets('dismissing the picker changes nothing', (tester) async {
      await pumpSession(tester, mode: TouchMode.touchpad);
      await tester.tap(find.byTooltip('Touch mode: Touchpad mode. Tap to change.'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(MobilePrefs.instance.touchMode, TouchMode.touchpad);
    });

    testWidgets('the toolbar folds into one button and back', (tester) async {
      await pumpSession(tester);
      await tester.tap(find.byTooltip('Hide toolbar'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show keyboard'), findsNothing);
      await tester.tap(find.byTooltip('Show toolbar'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Show keyboard'), findsOneWidget);
    });

    testWidgets('every toolbar button is at least 44 points', (tester) async {
      await pumpSession(tester);
      for (final tip in ['Show keyboard', 'Special keys', 'More', 'Hide toolbar']) {
        final size = tester.getSize(find.byTooltip(tip));
        expect(size.width, greaterThanOrEqualTo(44), reason: tip);
        expect(size.height, greaterThanOrEqualTo(44), reason: tip);
      }
    });
  });

  group('keyboard', () {
    testWidgets(
      'Android allows IME candidates without autocorrection or learning',
      (tester) async {
        await pumpSession(tester);
        await tester.tap(find.byTooltip('Show keyboard'));
        await tester.pump();
        final config = tester.testTextInput.setClientArgs!;
        expect(config['enableSuggestions'], isTrue);
        expect(config['obscureText'], isFalse);
        expect(config['autocorrect'], isFalse);
        expect(config['enableIMEPersonalizedLearning'], isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('typing sends text; backspace and enter are keys', (tester) async {
      final s = await pumpSession(tester);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(find.byTooltip('Hide keyboard'), findsOneWidget);

      tester.testTextInput.enterText('  hi');
      await tester.pump();
      expect(inputs(s), ['text hi']);

      tester.testTextInput.enterText(' ');
      await tester.pump();
      expect(inputs(s).sublist(1), [
        'key ${hex(Hid.backspace)} down',
        'key ${hex(Hid.backspace)} up',
      ]);

      tester.testTextInput.enterText('  a\nb');
      await tester.pump();
      expect(inputs(s).sublist(3), [
        'text a',
        'key ${hex(Hid.enter)} down',
        'key ${hex(Hid.enter)} up',
        'text b',
      ]);
    });

    testWidgets('text still being composed is held back until it is committed', (tester) async {
      final s = await pumpSession(tester);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '  ni',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 2, end: 4),
        ),
      );
      await tester.pump();
      expect(inputs(s), isEmpty);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '  你', selection: TextSelection.collapsed(offset: 3)),
      );
      await tester.pump();
      expect(inputs(s), ['text 你']);
    });

    testWidgets('the keyboard button hides the keyboard again', (tester) async {
      await pumpSession(tester);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      await tester.tap(find.byTooltip('Hide keyboard'));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.byTooltip('Show keyboard'), findsOneWidget);
    });

    testWidgets('a hardware Escape key reaches the remote side', (tester) async {
      final s = await pumpSession(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(inputs(s), ['key ${hex(Hid.escape)} down', 'key ${hex(Hid.escape)} up']);
    });
  });

  group('special keys', () {
    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('plain keys are sent as presses', (tester) async {
      final s = await pumpSession(tester);
      await open(tester);
      await tester.tap(find.text('Esc'));
      await tester.tap(find.text('Tab'));
      await tester.tap(find.text('Home'));
      await tester.pump();
      expect(inputs(s), [
        'key ${hex(Hid.escape)} down',
        'key ${hex(Hid.escape)} up',
        'key ${hex(Hid.tab)} down',
        'key ${hex(Hid.tab)} up',
        'key ${hex(Hid.home)} down',
        'key ${hex(Hid.home)} up',
      ]);
    });

    testWidgets('arrow keys repeat while held', (tester) async {
      final s = await pumpSession(tester);
      await open(tester);
      final g = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Left')));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump();
      final downs = inputs(s).where((l) => l == 'key ${hex(Hid.arrowLeft)} down').length;
      expect(downs, greaterThan(3));
      expect(inputs(s).last, 'key ${hex(Hid.arrowLeft)} up');
    });

    testWidgets('Ctrl latches for the next soft-keyboard character only', (tester) async {
      final s = await pumpSession(tester);
      await open(tester);
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      expect(inputs(s), ['key ${hex(Hid.ctrl)} down']);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      tester.testTextInput.enterText('  c');
      await tester.pump();
      expect(inputs(s).sublist(1), [
        'key ${hex(Hid.forCharacter('c')!)} down',
        'key ${hex(Hid.forCharacter('c')!)} up',
        'key ${hex(Hid.ctrl)} up',
      ]);
      tester.testTextInput.enterText('  c');
      await tester.pump();
      expect(inputs(s).last, 'text c');
    });

    testWidgets('a long press locks a modifier until it is tapped again', (tester) async {
      final s = await pumpSession(tester);
      await open(tester);
      await tester.longPress(find.text('Shift'));
      await tester.pump();
      expect(s.debugKeysDown, {Hid.shift});
      await tester.tap(find.text('Tab'));
      await tester.pump();
      expect(s.debugKeysDown, {Hid.shift});
      await tester.tap(find.text('Shift'));
      await tester.pump();
      expect(s.debugKeysDown, isEmpty);
    });

    testWidgets('function keys and Ctrl+Alt+Del are behind "More keys"', (tester) async {
      final s = await pumpSession(tester);
      await open(tester);
      expect(find.text('F5'), findsNothing);
      await tester.tap(find.text('More keys'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('F5'));
      await tester.ensureVisible(find.text('Ctrl+Alt+Del'));
      await tester.pump();
      await tester.tap(find.text('Ctrl+Alt+Del'));
      await tester.pump();
      expect(inputs(s), contains('key ${hex(Hid.functionKeys[4])} down'));
      expect(inputs(s).last, 'ctrl-alt-del');
      expect(find.text('Ctrl+Alt+Del sent'), findsOneWidget);
    });

    testWidgets('every key is at least 44 points', (tester) async {
      await pumpSession(tester);
      await open(tester);
      await tester.tap(find.text('More keys'));
      await tester.pumpAndSettle();
      for (final label in ['Esc', 'Ctrl', 'F1', 'F12', 'Home', 'PgUp']) {
        final box = tester.getSize(
          find.ancestor(of: find.text(label), matching: find.byType(AnimatedContainer)).first,
        );
        expect(box.width, greaterThanOrEqualTo(44), reason: label);
        expect(box.height, greaterThanOrEqualTo(44), reason: label);
      }
    });
  });

  group('compact keys', () {
    testWidgets('with the soft keyboard up the keys become one scrolling row', (tester) async {
      await pumpSession(tester);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      expect(find.text('More keys'), findsNothing);
      expect(find.text('F12'), findsOneWidget);
      expect(find.text('Ctrl+Alt+Del'), findsOneWidget);
      final panel = tester.getSize(find.byType(SingleChildScrollView).last);
      expect(panel.height, lessThan(70));
    });

    testWidgets('held sideways the keys are one row as well, and still reach the remote side', (
      tester,
    ) async {
      final s = await pumpSession(tester, size: kPhoneLandscape);
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      expect(find.text('More keys'), findsNothing);
      await tester.ensureVisible(find.text('F7'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('F7'));
      await tester.pump();
      expect(inputs(s), contains('key ${hex(Hid.functionKeys[6])} down'));
    });
  });

  group('options sheet', () {
    Future<void> openMore(WidgetTester tester) async {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
    }

    testWidgets('view only stops all input and turns one-finger moves into panning', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      await openMore(tester);
      await tester.tap(find.text('View only'));
      await tester.pumpAndSettle();
      expect(s.viewOnly, isTrue);
      await tester.tapAt(const Offset(195, 20)); // dismiss the sheet
      await tester.pumpAndSettle();
      expect(find.text('View only'), findsOneWidget); // badge
      await tapAt(tester, centre);
      expect(inputs(s), isEmpty);
    });

    testWidgets('quality can be changed', (tester) async {
      final s = await pumpSession(tester);
      await openMore(tester);
      await tester.tap(find.text('Picture quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speed first'));
      await tester.pumpAndSettle();
      expect(s.quality, QualityPreset.speed);
    });

    testWidgets('the second display can be chosen', (tester) async {
      final s = await pumpSession(tester);
      await openMore(tester);
      await tester.tap(find.text('Display'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Display 2'));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
    });

    testWidgets('Ctrl+Alt+Del can be sent from the sheet', (tester) async {
      final s = await pumpSession(tester);
      await openMore(tester);
      await scrollTo(tester, find.text('Send Ctrl+Alt+Del'));
      await tester.tap(find.text('Send Ctrl+Alt+Del'));
      await tester.pumpAndSettle();
      expect(inputs(s), ['ctrl-alt-del']);
    });

    testWidgets('the gesture help lists the two modes, and the scroll bar', (tester) async {
      await pumpSession(tester);
      await openMore(tester);
      await scrollTo(tester, find.text('Touch gestures'));
      await tester.tap(find.text('Touch gestures'));
      await tester.pumpAndSettle();
      expect(find.text('Touchpad mode'), findsOneWidget);
      expect(find.text('Workspace mode'), findsNothing);
      expect(find.text('Double tap'), findsOneWidget);
      expect(find.text('Left click at the cursor'), findsOneWidget);
      expect(find.text('Touch and hold, then lift'), findsOneWidget);
      expect(find.text('Right click at the cursor'), findsOneWidget);
      expect(find.text('Fit the picture to the screen'), findsOneWidget);
      await tester.dragUntilVisible(
        find.text('Direct tap'),
        find.byType(ListView).first,
        const Offset(0, -80),
      );
      // Both modes have the bar.
      expect(find.text('Drag the scroll bar'), findsNWidgets(2));
      expect(find.text('Scroll about three lines'), findsNWidgets(2));
      expect(find.text('Direct tap'), findsOneWidget);
      // One finger moves the picture there, and nothing drags.
      expect(find.text('Move the picture'), findsOneWidget);
      expect(find.text('Double click where you touch'), findsOneWidget);
      expect(find.textContaining('Drag from where'), findsNothing);
      // In direct tap mode two fingers move a zoomed-in picture before they scroll.
      expect(
        find.text('Scroll; a zoomed-in picture moves first, then scrolls at its edge'),
        findsWidgets,
      );
    });

    testWidgets('cursor speed and natural scrolling are saved', (tester) async {
      await pumpSession(tester);
      await openMore(tester);
      await scrollTo(tester, find.byType(Slider));
      await tester.drag(find.byType(Slider), const Offset(200, 0));
      await tester.pump();
      expect(MobilePrefs.instance.pointerSpeed, greaterThan(1));
      await tester.dragUntilVisible(
        find.text('Natural scrolling'),
        find.byType(ListView).first,
        const Offset(0, -80),
      );
      await tester.tap(find.text('Natural scrolling'));
      await tester.pump();
      expect(MobilePrefs.instance.naturalScroll, isFalse);
    });
  });

  group('ending', () {
    testWidgets('disconnecting asks first and ends the session', (tester) async {
      final s = await pumpSession(tester);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.text('Disconnect'),
        find.byType(ListView).first,
        const Offset(0, -120),
      );
      // The sheet got longer with the remote computer section.
      await tester.ensureVisible(find.text('Disconnect'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect from Office PC?'), findsOneWidget);
      await tester.tap(find.text('Stay connected'));
      await tester.pumpAndSettle();
      expect((s as dynamic).isClosed, isFalse);
    });

    testWidgets('system back returns home during reconnect and keeps the session', (tester) async {
      final session = _DelayedCloseSession();
      await _pushSession(tester, session);
      session.simulateLinkReconnecting(attempt: 2);
      await _pumpRouteTransition(tester);
      await tester.binding.handlePopRoute();
      await _pumpRouteTransition(tester);
      expect(find.byKey(_homeKey), findsOneWidget);
      expect(session.closeCalls, 0);
      await tester.pumpAndSettle();
      expect(find.byType(SessionPage, skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
      session.closeGate.complete();
    });

    testWidgets('toolbar disconnect returns home during reconnect while close is pending', (
      tester,
    ) async {
      final session = _DelayedCloseSession();
      await _pushSession(tester, session);
      session.simulateLinkReconnecting(attempt: 2);
      await _pumpRouteTransition(tester);
      expect(find.text('Network unstable, reconnecting… (attempt 2)'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await _pumpRouteTransition(tester);
      await tester.dragUntilVisible(
        find.text('Disconnect'),
        find.byType(ListView).first,
        const Offset(0, -120),
      );
      await tester.ensureVisible(find.text('Disconnect'));
      await _pumpRouteTransition(tester);
      await tester.tap(find.text('Disconnect'));
      await _pumpRouteTransition(tester);
      expect(find.text('Disconnect from Office PC?'), findsOneWidget);
      expect(session.closeCalls, 0);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await _pumpRouteTransition(tester);

      expect(find.byKey(_homeKey), findsOneWidget);
      expect(session.closeCalls, 1);
      expect(session.isClosed, isFalse);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(find.byType(SessionPage, skipOffstage: false), findsNothing);
      expect(session.closeCalls, 1);

      session.closeGate.complete();
      await tester.pumpAndSettle();
      expect(session.isClosed, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('cancelling a restart returns home even if background close fails', (tester) async {
      final session = _DelayedCloseSession();
      await _pushSession(tester, session);
      final restart = Completer<void>();
      session.mockRestartGate = restart.future;
      final power = session.power(RemotePowerAction.restart, reconnect: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Cancel and disconnect'));
      await _pumpRouteTransition(tester);
      expect(find.byKey(_homeKey), findsOneWidget);
      expect(session.closeCalls, 1);
      expect(session.isClosed, isFalse);

      session.closeGate.completeError(const KdError('network', 'No close acknowledgement'));
      await tester.pumpAndSettle();
      expect(session.isClosed, isTrue);
      expect(tester.takeException(), isNull);
      restart.complete();
      await power;
    });

    testWidgets('when the other side ends the session the reason is shown', (tester) async {
      final s = await pumpSession(tester);
      s.simulateRemoteDisconnect();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.textContaining('The other side ended the session.'), findsOneWidget);
      expect(find.text('Back to home'), findsOneWidget);
    });

    testWidgets('a withdrawn permission is named, not reported as unexpected', (tester) async {
      final s = await pumpSession(tester);
      s.mockEndSession(KdErrorCode.permissionDenied);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('The other side withdrew your access.'), findsOneWidget);
      expect(find.textContaining('ended unexpectedly'), findsNothing);
    });
  });

  group('layout', () {
    testWidgets('a gesture hint is shown once and can be dismissed', (tester) async {
      await pumpSession(tester, coach: true);
      expect(find.textContaining('Slide to move the cursor, tap to click'), findsOneWidget);
      expect(find.text('Got it'), findsOneWidget);
      await tester.tap(find.text('Got it'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Slide to move the cursor'), findsNothing);
    });

    testWidgets('the hint of the direct mode says what that mode does', (tester) async {
      await pumpSession(tester, mode: TouchMode.direct, coach: true);
      expect(find.textContaining('Tap to click where you touch'), findsOneWidget);
      expect(find.textContaining('Slide one finger to move the picture'), findsOneWidget);
      expect(find.text('Touch gestures have changed'), findsNothing);
    });

    testWidgets('the first hint after the change says what is different, and only once', (
      tester,
    ) async {
      await pumpSession(tester, coach: true);
      expect(find.text('Touch gestures have changed'), findsOneWidget);
      expect(find.textContaining('no longer scrolls'), findsOneWidget);
      expect(find.textContaining('no longer a right click'), findsOneWidget);
      expect(MobilePrefs.instance.gestureNoticeSeen, isTrue);
      await tester.tap(find.text('Got it'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Touch gestures have changed'), findsNothing);
      // Another run of the app, the same phone: no hint, it was shown.
      final prefs = MobilePrefs.instance;
      await tester.pumpWidget(const SizedBox());
      resetSessionCoach();
      await pumpSession(tester, coach: true, prefs: prefs);
      expect(find.text('Touch gestures have changed'), findsNothing);
      expect(find.textContaining('Slide to move the cursor, tap to click'), findsNothing);
    });

    for (final (name, size, scale) in [
      ('small phone', kSmallPhone, 1.0),
      ('landscape', kPhoneLandscape, 1.0),
      ('large text', kPhone, 1.3),
      ('small phone and large text', kSmallPhone, 1.3),
    ]) {
      testWidgets('nothing overflows on a $name', (tester) async {
        await pumpSession(tester, size: size, textScale: scale, coach: true);
        await tester.tap(find.text('Got it'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byTooltip('Special keys'));
        await tester.pump(const Duration(milliseconds: 300));
        if (find.text('More keys').evaluate().isNotEmpty) {
          await tester.tap(find.text('More keys'));
          await tester.pump(const Duration(milliseconds: 400));
        }
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('texts are available in Chinese', (tester) async {
      await pumpSession(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.byTooltip('显示键盘'), findsOneWidget);
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('会话选项'), findsOneWidget);
    });
  });
}
