import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar.dart';
import 'package:kubedesk_mobile/features/session/scroll_stick.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_toolbar.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

final _stick = find.byKey(const ValueKey('toolbar-scroll-stick'));
final _stickButton = find.byType(ScrollStickButton);
final _pad = find.byKey(const ValueKey('scroll-stick-pad'));
final _knob = find.byKey(const ValueKey('scroll-stick-knob'));
final _track = find.byKey(const ValueKey('scroll-track'));

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  bool zh = false,
  bool dark = false,
}) async {
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  skipSessionCoach();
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
    prefs: prefs,
    settings: AppSettings(
      serverAddress: kTestServer,
      language: zh ? LanguageSetting.zh : LanguageSetting.en,
      theme: dark ? ThemeSetting.dark : ThemeSetting.light,
    ),
  );
  return session;
}

List<String> _inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

/// What the session was sent as scrolling, summed: (dx, dy).
Offset _sum(MockRemoteSession s) => s.debugScrollEvents
    .where((e) => e.phase == ScrollPhase.changed)
    .fold(Offset.zero, (a, e) => a + Offset(e.dx, e.dy));

List<ScrollPhase?> _phases(MockRemoteSession s) => [for (final e in s.debugScrollEvents) e.phase];

void main() {
  setUp(resetSessionCoach);

  group('the button', () {
    testWidgets('is in the middle of the toolbar, between the keys and the rest', (tester) async {
      await _pump(tester);
      expect(_stick, findsOneWidget);
      final bar = tester.getRect(find.byType(SessionToolbar));
      final at = tester.getCenter(_stick);
      expect((at.dx - bar.center.dx).abs(), lessThan(60));
      // After the special keys and before the options.
      expect(at.dx, greaterThan(tester.getCenter(find.byTooltip('Special keys')).dx));
      expect(at.dx, lessThan(tester.getCenter(find.byTooltip('More')).dx));
      expect(tester.getSize(_stick), const Size(48, 48));
      expect(_pad, findsNothing);
    });

    testWidgets('is there in both touch modes', (tester) async {
      await _pump(tester, mode: TouchMode.direct);
      expect(_stick, findsOneWidget);
    });

    testWidgets('has a name and a hint for a screen reader, in both languages', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester);
      expect(find.bySemanticsLabel('Scroll stick'), findsOneWidget);
      final node = tester.getSemantics(find.bySemanticsLabel('Scroll stick'));
      expect(node.hint, contains('Press and hold'));
      handle.dispose();
      await tester.pumpWidget(const SizedBox());
      final handle2 = tester.ensureSemantics();
      await _pump(tester, zh: true);
      expect(find.bySemanticsLabel('滚轮摇杆'), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('滚轮摇杆')).hint, contains('按住'));
      handle2.dispose();
    });

    testWidgets('a tap says how it is used and sends nothing', (tester) async {
      final s = await _pump(tester);
      await tester.tap(_stick);
      await tester.pump(ms(100));
      expect(find.textContaining('Press and hold, then slide up, down, left or right'), findsOne);
      expect(s.debugScrollEvents, isEmpty);
      expect(_inputs(s), isEmpty);
      expect(_pad, findsNothing);
      await tester.pump(ms(3500));
    });

    testWidgets('a screen reader scrolls a line at a time with the scroll actions', (tester) async {
      final handle = tester.ensureSemantics();
      final s = await _pump(tester);
      final node = tester.getSemantics(find.bySemanticsLabel('Scroll stick'));
      final actions = node.getSemanticsData();
      expect(actions.hasAction(SemanticsAction.scrollDown), isTrue);
      expect(actions.hasAction(SemanticsAction.scrollLeft), isTrue);
      tester.semantics.performAction(
        find.semantics.byLabel('Scroll stick'),
        SemanticsAction.scrollRight,
      );
      await tester.pump();
      expect(_sum(s), const Offset(40, 0));
      handle.dispose();
    });
  });

  group('held and slid', () {
    testWidgets(
      'the indicator opens above the button, clear of the toolbar, and goes when it lifts',
      (
        tester,
      ) async {
        await _pump(tester);
        final at = tester.getCenter(_stick);
        final toolbar = tester.getRect(find.byType(SessionToolbar));
        final g = await tester.startGesture(at);
        await tester.pump(ms(200));
        expect(_pad, findsOneWidget);
        final pad = tester.getRect(_pad);
        // Straight above the button, 88 up: where the thumb does not hide it.
        expect(pad.center.dx, closeTo(at.dx, 0.01));
        expect(pad.center.dy, closeTo(at.dy - 88, 0.01));
        expect(pad.bottom, lessThan(toolbar.top), reason: 'it does not touch the toolbar');
        expect(pad.top, greaterThanOrEqualTo(0));
        // The knob is in its middle until the finger moves.
        expect(tester.getCenter(_knob), pad.center);
        await g.moveBy(const Offset(0, -30));
        await tester.pump(ms(50));
        // In proportion: the finger can go 44, the knob 40.
        expect(tester.getCenter(_knob).dy, closeTo(pad.center.dy - 30 * 40 / 44, 0.01));
        expect(tester.getCenter(_knob).dx, closeTo(pad.center.dx, 0.01));
        await g.moveBy(const Offset(0, -200));
        await tester.pump(ms(50));
        expect(tester.getCenter(_knob).dy, closeTo(pad.center.dy - 40, 0.01), reason: 'the rim');
        await g.up();
        await tester.pump(ms(300));
        expect(_pad, findsNothing);
        expect(_knob, findsNothing);
      },
    );

    testWidgets('the knob goes the way the finger goes, as far as the push is hard', (
      tester,
    ) async {
      await _pump(tester);
      final at = tester.getCenter(_stick);
      final g = await tester.startGesture(at);
      await tester.pump(ms(100));
      final middle = tester.getCenter(_pad);
      var last = 0.0;
      for (final d in [10.0, 18.0, 28.0, 40.0]) {
        await g.moveTo(at + Offset(d, -d / 2));
        await tester.pump(ms(20));
        final off = tester.getCenter(_knob) - middle;
        // The same way as the finger, and farther the farther the finger is.
        expect(off.dx, greaterThan(0));
        expect(off.dy, lessThan(0));
        expect(off.dy / off.dx, closeTo(-0.5, 0.001));
        expect(off.distance, greaterThan(last));
        last = off.distance;
      }
      await g.up();
      await tester.pump(ms(300));
    });

    for (final (name, move, sign) in const [
      ('up', Offset(0, -30), Offset(0, -1)),
      ('down', Offset(0, 30), Offset(0, 1)),
      ('left', Offset(-30, 0), Offset(-1, 0)),
      ('right', Offset(30, 0), Offset(1, 0)),
    ]) {
      testWidgets('$name scrolls that way, in a run with phases, and sends no click', (
        tester,
      ) async {
        final s = await _pump(tester);
        final g = await tester.startGesture(tester.getCenter(_stick));
        await g.moveBy(move);
        await tester.pump(ms(500));
        await g.up();
        await tester.pump(ms(100));
        final sum = _sum(s);
        expect(sum.dx.sign, sign.dx);
        expect(sum.dy.sign, sign.dy);
        expect(sum.distance, greaterThan(300));
        final phases = _phases(s);
        expect(phases.first, ScrollPhase.began);
        expect(phases.last, ScrollPhase.ended);
        expect(_inputs(s).where((l) => l.startsWith('button')), isEmpty);
        await tester.pump(ms(1500));
      });
    }

    testWidgets('a push down as far as there is screen reaches the rim of the indicator', (
      tester,
    ) async {
      final s = await _pump(tester);
      final at = tester.getCenter(_stick);
      final g = await tester.startGesture(at);
      await g.moveBy(const Offset(0, 28));
      await tester.pump(ms(50));
      final room = 844 - at.dy;
      final controller = tester.widget<ScrollStickButton>(_stickButton).controller;
      expect(controller.downReach, closeTo(room - 6, 0.01));
      // 28 of the 30 there are: nearly the rim; the whole of them is the rim.
      final pad = tester.getRect(_pad);
      expect(tester.getCenter(_knob).dy - pad.center.dy, greaterThan(30));
      await g.moveBy(const Offset(0, 2));
      await tester.pump(ms(320));
      expect(tester.getCenter(_knob).dy - pad.center.dy, closeTo(40, 0.01));
      // The indicator is all on the screen, the knob with it.
      expect(pad.bottom, lessThanOrEqualTo(844));
      expect(tester.getRect(_knob).bottom, lessThanOrEqualTo(844));
      await g.up();
      await tester.pump(ms(50));
      expect(_sum(s).dy, greaterThan(500), reason: 'a push to the edge is a fast scroll');
    });

    testWidgets('a diagonal slide scrolls both ways at once', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(25, -25));
      await tester.pump(ms(400));
      await g.up();
      await tester.pump(ms(50));
      final both = s.debugScrollEvents.where((e) => e.phase == ScrollPhase.changed);
      expect(both.every((e) => e.dx > 0 && e.dy < 0), isTrue);
      expect(_sum(s).dx.abs(), closeTo(_sum(s).dy.abs(), 0.5));
    });

    testWidgets('the further the finger, the faster', (tester) async {
      final s = await _pump(tester);
      final rates = <double>[];
      for (final d in [14.0, 24.0, 34.0, 44.0]) {
        final before = _sum(s).dy;
        final g = await tester.startGesture(tester.getCenter(_stick));
        await g.moveBy(Offset(0, -d));
        await tester.pump(ms(320));
        await g.up();
        await tester.pump(ms(50));
        rates.add(before - _sum(s).dy);
      }
      for (var i = 1; i < rates.length; i++) {
        expect(rates[i], greaterThan(rates[i - 1] * 1.4), reason: '$rates');
      }
      // A touch of it goes a line or so; the rim goes screens.
      expect(rates.first, lessThan(120));
      expect(rates.last, greaterThan(800));
    });

    testWidgets('lifting stops it at once', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(0, -44));
      await tester.pump(ms(300));
      await g.up();
      await tester.pump();
      final count = s.debugScrollEvents.length;
      final sum = _sum(s);
      await tester.pump(ms(800));
      expect(s.debugScrollEvents.length, count);
      expect(_sum(s), sum);
      expect(_phases(s).last, ScrollPhase.ended);
    });

    testWidgets('a touch that does not leave the middle scrolls nothing', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(3, 4));
      await tester.pump(ms(500));
      await g.up();
      await tester.pump(ms(50));
      expect(s.debugScrollEvents, isEmpty);
    });

    testWidgets('takes only the first finger', (tester) async {
      final s = await _pump(tester);
      final first = await tester.startGesture(tester.getCenter(_stick), pointer: 1);
      final second = await tester.startGesture(
        tester.getCenter(_stick) + const Offset(10, 0),
        pointer: 2,
      );
      await second.moveBy(const Offset(0, -40));
      await tester.pump(ms(300));
      expect(s.debugScrollEvents, isEmpty, reason: 'the second one is not the stick\'s');
      await first.moveBy(const Offset(0, 30));
      await tester.pump(ms(100));
      expect(s.debugScrollEvents, isNotEmpty);
      await first.up();
      await second.up();
      await tester.pump(ms(50));
    });

    testWidgets('works in the direct mode, and puts no click on the picture', (tester) async {
      final s = await _pump(tester, mode: TouchMode.direct);
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(0, 30));
      await tester.pump(ms(300));
      await g.up();
      await tester.pump(ms(50));
      expect(_sum(s).dy, greaterThan(100));
      expect(_inputs(s).where((l) => l.startsWith('button')), isEmpty);
    });
  });

  group('and the scroll bar', () {
    testWidgets('both are there, and neither covers the other', (tester) async {
      await _pump(tester);
      expect(find.byType(RemoteScrollBar), findsOneWidget);
      expect(_stick, findsOneWidget);
      expect(
        tester.getRect(find.byType(RemoteScrollBar)).overlaps(tester.getRect(_stick)),
        isFalse,
      );
    });

    testWidgets('the bar scrolls as before when the stick is not held', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_track));
      await g.moveBy(const Offset(0, 30));
      await g.moveBy(const Offset(0, 30));
      await g.up();
      await tester.pump(ms(100));
      expect(_sum(s).dy, greaterThan(0));
    });

    testWidgets('while the stick is held the bar is not heard, and the other way round', (
      tester,
    ) async {
      final s = await _pump(tester);
      final stick = await tester.startGesture(tester.getCenter(_stick), pointer: 1);
      await stick.moveBy(const Offset(0, -30));
      await tester.pump(ms(200));
      final before = s.debugScrollEvents.length;
      final bar = await tester.startGesture(tester.getCenter(_track), pointer: 2);
      await bar.moveBy(const Offset(0, 60));
      await bar.up();
      await tester.tap(find.byKey(const ValueKey('scroll-arrow-down')));
      await tester.pump(ms(32));
      // Only the stick's own steps came, all of them upwards.
      final came = s.debugScrollEvents.skip(before).where((e) => e.phase == ScrollPhase.changed);
      expect(came.every((e) => e.dy < 0), isTrue);
      expect(_phases(s).where((p) => p == ScrollPhase.began), hasLength(1));
      await stick.up();
      await tester.pump(ms(600));
      expect(_phases(s).where((p) => p == ScrollPhase.began), hasLength(1));

      // The bar held: the stick is not taken.
      final holding = await tester.startGesture(tester.getCenter(_track), pointer: 3);
      await holding.moveBy(const Offset(0, 20));
      final padBefore = _pad.evaluate().length;
      final other = await tester.startGesture(tester.getCenter(_stick), pointer: 4);
      await tester.pump(ms(100));
      expect(_pad.evaluate().length, padBefore);
      expect(_pad, findsNothing);
      await other.up();
      await holding.up();
      await tester.pumpAndSettle();
    });
  });

  group('where nothing can be sent', () {
    testWidgets('the stick is dimmed and takes no finger while the phone only watches', (
      tester,
    ) async {
      final s = await _pump(tester);
      await s.setViewOnly(true);
      await tester.pump();
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(0, 30));
      await tester.pump(ms(300));
      expect(_pad, findsNothing);
      expect(s.debugScrollEvents, isEmpty);
      await g.up();
      await tester.pump(ms(50));
    });

    testWidgets('a run that is open is cancelled when the phone is switched to view only', (
      tester,
    ) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_stick));
      await g.moveBy(const Offset(0, 30));
      await tester.pump(ms(100));
      await s.setViewOnly(true);
      await tester.pump(ms(100));
      // (The session itself sends nothing more once it only watches.)
      expect(_pad, findsNothing);
      final count = s.debugScrollEvents.length;
      await tester.pump(ms(300));
      expect(s.debugScrollEvents.length, count);
      await g.up();
      await tester.pump(ms(50));
    });
  });

  group('on a small screen', () {
    for (final (name, size) in [
      ('small phone', kSmallPhone),
      ('landscape', kPhoneLandscape),
    ]) {
      testWidgets('the toolbar with the stick fits a $name', (tester) async {
        await _pump(tester, size: size);
        expect(tester.takeException(), isNull);
        final bar = tester.getRect(find.byType(SessionToolbar));
        expect(bar.right, lessThanOrEqualTo(size.width));
        expect(tester.getRect(_stick).width, greaterThan(34));
        // The indicator is all on the screen, pushed any way, and clear of the toolbar.
        final g = await tester.startGesture(tester.getCenter(_stick));
        for (final move in const [Offset(40, -20), Offset(-60, 20), Offset(30, 60)]) {
          await g.moveBy(move);
          await tester.pump(ms(100));
          final pad = tester.getRect(_pad);
          expect(pad.left, greaterThanOrEqualTo(0));
          expect(pad.right, lessThanOrEqualTo(size.width));
          expect(pad.top, greaterThanOrEqualTo(0));
          expect(pad.bottom, lessThanOrEqualTo(bar.top + 1));
          final knob = tester.getRect(_knob);
          expect(knob.left, greaterThanOrEqualTo(0));
          expect(knob.right, lessThanOrEqualTo(size.width));
          expect(knob.top, greaterThanOrEqualTo(0));
          expect(knob.bottom, lessThanOrEqualTo(size.height));
        }
        expect(tester.takeException(), isNull);
        await g.up();
        await tester.pump(ms(300));
      });
    }
  });

  testWidgets('the gesture help lists it for both modes', (tester) async {
    await _pump(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('Touch gestures'),
      find.byType(ListView).first,
      const Offset(0, -80),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Touch gestures'));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('Direct tap'),
      find.byType(ListView).first,
      const Offset(0, -80),
    );
    expect(find.text('Hold the scroll stick, then slide'), findsWidgets);
  });
}
