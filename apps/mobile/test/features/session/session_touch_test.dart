import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

/// The centre of the picture on a 390 x 844 phone: remote (960, 540).
const _centre = Offset(195, 422);

Duration ms(int v) => Duration(milliseconds: v);

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  bool cursorFollow = false,
}) async {
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  skipSessionCoach();
  final session = MockRemoteSession(
    options: MockOptions.test(platform: DevicePlatform.android, cursorFollow: cursorFollow),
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
  return session;
}

List<String> _inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

TouchEngine _engine(WidgetTester tester) =>
    tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;

void main() {
  setUp(resetSessionCoach);

  group('touchpad mode on the page', () {
    testWidgets('a tap clicks at the cursor, wherever the finger is', (tester) async {
      final s = await _pump(tester);
      final before = s.debugMousePosition;
      for (final at in [const Offset(40, 300), const Offset(350, 600)]) {
        final g = await tester.startGesture(at);
        await tester.pump(ms(50));
        await g.up();
        await tester.pump(ms(80));
      }
      // Two clicks on the very same remote point, without a move: a double click.
      expect(_inputs(s), [
        'button left down',
        'button left up',
        'button left down',
        'button left up',
      ]);
      expect(s.debugMousePosition, before);
      await tester.pump(ms(1500));
    });

    testWidgets('one finger moves the cursor relatively and does not scroll or click', (
      tester,
    ) async {
      final s = await _pump(tester);
      final before = s.debugMousePosition;
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(0, 20));
      await g.moveBy(const Offset(30, 0));
      await g.up();
      await tester.pump();
      expect(s.debugMousePosition.dx, greaterThan(before.dx));
      expect(s.debugMousePosition.dy, greaterThan(before.dy));
      expect(_inputs(s).any((l) => l.startsWith('button')), isFalse);
      expect(_inputs(s).any((l) => l.startsWith('wheel')), isFalse);
      expect(s.debugScrollEvents, isEmpty);
      // The cursor is where it was left; the next stroke goes on from there.
      final left = s.debugMousePosition;
      final h = await tester.startGesture(const Offset(300, 700));
      await h.moveBy(const Offset(0, 20));
      await h.up();
      await tester.pump();
      expect(s.debugMousePosition.dx, closeTo(left.dx, 0.01));
      expect(s.debugMousePosition.dy, greaterThan(left.dy));
      await tester.pump(ms(1500));
    });

    testWidgets('long press: the magnifier, and lifting without a slide right clicks', (
      tester,
    ) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(300));
      expect(find.byKey(const ValueKey('loupe')), findsNothing);
      await tester.pump(ms(100));
      expect(find.byKey(const ValueKey('loupe-armed')), findsOneWidget);
      expect(find.text('Right click'), findsOneWidget);
      expect(_inputs(s), isEmpty, reason: 'nothing is pressed yet');
      await g.up();
      await tester.pumpAndSettle();
      expect(_inputs(s), ['button right down', 'button right up']);
      expect(find.byKey(const ValueKey('loupe')), findsNothing);
      await tester.pump(ms(1500));
    });

    testWidgets('long press, then slide: the left button goes down with the slide, and up with the '
        'lift', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      expect(_inputs(s).any((l) => l.startsWith('button')), isFalse);
      await g.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(find.text('Dragging'), findsOneWidget);
      expect(find.byKey(const ValueKey('loupe-dragging')), findsOneWidget);
      expect(_inputs(s).where((l) => l.startsWith('button')), ['button left down']);
      await g.moveBy(const Offset(20, 10));
      await g.up();
      await tester.pumpAndSettle();
      final log = _inputs(s);
      expect(log.where((l) => l.startsWith('button')), ['button left down', 'button left up']);
      expect(log[log.indexOf('button left down') + 1], startsWith('move'));
      expect(log.last, 'button left up');
      expect(find.text('Dragging'), findsNothing);
      await tester.pump(ms(1500));
    });

    testWidgets('a second finger during a long press changes nothing', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      final tap = await tester.startGesture(const Offset(300, 300), pointer: 2);
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('loupe-armed')), findsOneWidget);
      expect(_inputs(s), isEmpty);
      await g.up();
      await tester.pumpAndSettle();
      expect(_inputs(s), ['button right down', 'button right up']);
      await tester.pump(ms(1500));
    });

    testWidgets('exchanging the buttons applies here too', (tester) async {
      final s = await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, swapMouseButtons: true),
      );
      final tap = await tester.startGesture(_centre);
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump(ms(80));
      expect(_inputs(s), ['button right down', 'button right up']);
      final hold = await tester.startGesture(_centre);
      await tester.pump(ms(400));
      await hold.up();
      await tester.pumpAndSettle();
      expect(_inputs(s).skip(2), ['button left down', 'button left up']);
      await tester.pump(ms(1500));
    });

    testWidgets('two fingers move the picture and send nothing; tapping with two fits it', (
      tester,
    ) async {
      final s = await _pump(tester);
      final a = await tester.startGesture(_centre - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(_centre + const Offset(30, 0), pointer: 2);
      await a.moveBy(const Offset(-40, 0));
      await b.moveBy(const Offset(40, 0));
      await a.up();
      await b.up();
      await tester.pump();
      expect(_inputs(s), isEmpty);
      expect(s.debugScrollEvents, isEmpty);
      expect(find.byTooltip('Fit to screen'), findsOneWidget);
      final c = await tester.startGesture(_centre - const Offset(30, 0), pointer: 3);
      final d = await tester.startGesture(_centre + const Offset(30, 0), pointer: 4);
      await tester.pump(ms(80));
      await c.up();
      await d.up();
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsNothing);
      expect(_inputs(s), isEmpty);
    });

    testWidgets('the cursor is held at the edge of the screen when the picture is pulled from '
        'under it', (tester) async {
      final s = await _pump(tester);
      final a = await tester.startGesture(_centre - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(_centre + const Offset(30, 0), pointer: 2);
      for (var i = 0; i < 12; i++) {
        await a.moveBy(const Offset(25, 0));
        await b.moveBy(const Offset(25, 0));
      }
      await a.up();
      await b.up();
      await tester.pump();
      final engine = _engine(tester);
      final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
      expect(view.picture.left, greaterThan(0), reason: 'the picture was pulled aside');
      final at = view.toView(engine.cursor);
      // At the edge of the screen, far enough in for the whole of it to show.
      expect(at.dx, lessThanOrEqualTo(view.cursorArea.right));
      expect(at.dx, greaterThan(360));
      // The other computer's pointer went with it.
      expect(s.debugMousePosition, engine.cursor);
    });

    testWidgets('a session that allows viewing only sends nothing at all', (tester) async {
      final s = await _pump(tester);
      await s.setViewOnly(true);
      await tester.pump();
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(600));
      await g.up();
      await tester.pump();
      final h = await tester.startGesture(_centre);
      await h.moveBy(const Offset(0, 30));
      await h.up();
      await tester.pump(ms(100));
      expect(_inputs(s), isEmpty);
      expect(s.debugScrollEvents, isEmpty);
      expect(find.byKey(const ValueKey('loupe')), findsNothing);
    });

    testWidgets('changing the mode in the middle of a drag lets go of everything', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      await g.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(find.text('Dragging'), findsOneWidget);
      await MobilePrefs.instance.setTouchMode(TouchMode.direct);
      await tester.pump();
      expect(_inputs(s).last, 'button left up');
      expect(find.text('Dragging'), findsNothing);
      expect(find.byKey(const ValueKey('loupe')), findsNothing);
      await g.up();
      await tester.pump(ms(1500));
    });
  });

  group('the other computer moves its own pointer', () {
    testWidgets('the phone follows it when it was left alone for a second, smoothly', (
      tester,
    ) async {
      final s = await _pump(tester, cursorFollow: true);
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(0, 30));
      await g.up();
      await tester.pump();
      final engine = _engine(tester);
      final mine = engine.cursor;
      final sent = _inputs(s).length;
      s.simulateRemoteCursorMove(const Offset(200, 150));
      await tester.pump(ms(500));
      expect(engine.cursor, mine, reason: 'the finger was on the screen half a second ago');
      await tester.pump(ms(600));
      final seen = <Offset>[];
      for (var i = 0; i < 25; i++) {
        await tester.pump(ms(16));
        seen.add(engine.cursor);
      }
      expect(engine.cursor, const Offset(200, 150));
      expect(seen.toSet().length, greaterThan(4), reason: 'it glides');
      expect(_inputs(s).length, sent, reason: 'nothing was sent to the other computer');
    });

    testWidgets('a touch first keeps the phone\'s cursor, and the other pointer is put there', (
      tester,
    ) async {
      final s = await _pump(tester, cursorFollow: true);
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(0, 30));
      await g.up();
      await tester.pump();
      final engine = _engine(tester);
      final mine = engine.cursor;
      s.simulateRemoteCursorMove(const Offset(200, 150));
      await tester.pump(ms(400));
      final tap = await tester.startGesture(const Offset(300, 700));
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump(ms(3000));
      expect(engine.cursor, mine);
      expect(s.debugMousePosition, mine, reason: 'the click went to the phone\'s cursor');
      expect(_inputs(s).where((l) => l.startsWith('button')), [
        'button left down',
        'button left up',
      ]);
    });

    testWidgets('without the agreement to say so, a move of the pointer is no news', (
      tester,
    ) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(0, 30));
      await g.up();
      await tester.pump();
      final engine = _engine(tester);
      final mine = engine.cursor;
      s.simulateRemoteCursorMove(const Offset(200, 150));
      await tester.pump(ms(3000));
      expect(engine.cursor, mine);
    });

    testWidgets('before a finger has moved it, the cursor starts where the pointer is', (
      tester,
    ) async {
      final s = await _pump(tester, cursorFollow: true);
      final engine = _engine(tester);
      s.simulateRemoteCursorMove(const Offset(300, 200));
      await tester.pump();
      expect(engine.cursor, const Offset(300, 200));
    });

    testWidgets('another display starts the cursor over', (tester) async {
      final s = await _pump(tester);
      final engine = _engine(tester);
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(0, 30));
      await g.up();
      await tester.pump();
      await s.selectDisplay(2);
      await tester.pump();
      final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
      final cursor = engine.cursor;
      expect(cursor.dx, inInclusiveRange(0, view.remote.width));
      expect(cursor.dy, inInclusiveRange(0, view.remote.height));
      await tester.pump(ms(1500));
    });
  });

  group('layout', () {
    final looks = <(String, Size, double, bool, bool)>[
      ('phone, light, English', kPhone, 1, false, false),
      ('small phone, dark, Chinese, large text', const Size(320, 568), 1.3, true, true),
      ('landscape, dark', kPhoneLandscape, 1, true, false),
    ];
    for (final (name, size, scale, dark, zh) in looks) {
      testWidgets('the magnifier and the picker fit: $name', (tester) async {
        await _pump(
          tester,
          size: size,
          textScale: scale,
          settings: AppSettings(
            serverAddress: kTestServer,
            theme: dark ? ThemeSetting.dark : ThemeSetting.light,
            language: zh ? LanguageSetting.zh : LanguageSetting.en,
          ),
        );
        // The picture (1920 x 1080) is fitted in the middle, and the cursor is in the
        // middle of it: the magnifier is round it.
        final engine = _engine(tester);
        final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
        for (final remote in [
          const Offset(960, 540),
          const Offset(30, 30),
          const Offset(1890, 1050),
        ]) {
          engine.resetCursor(remote);
          await tester.pump();
          final finger = Offset(size.width * 0.3, size.height * 0.8);
          final g = await tester.startGesture(finger);
          await tester.pump(ms(450));
          final loupe = find.byKey(const ValueKey('loupe'));
          expect(loupe, findsOneWidget);
          expect(tester.takeException(), isNull);
          final ring = tester.getRect(loupe);
          expect(ring.left, greaterThanOrEqualTo(0));
          expect(ring.top, greaterThanOrEqualTo(0));
          expect(ring.right, lessThanOrEqualTo(size.width));
          expect(ring.bottom, lessThanOrEqualTo(size.height));
          expect(view.toView(engine.cursor), isNotNull);
          final tag = find.text(zh ? '右键' : 'Right click');
          expect(tag, findsOneWidget);
          final box = tester.getRect(tag);
          expect(box.left, greaterThanOrEqualTo(ring.left));
          expect(box.right, lessThanOrEqualTo(ring.right));
          await g.moveBy(const Offset(24, 0));
          await tester.pump();
          final dragging = find.text(zh ? '拖动中' : 'Dragging');
          expect(dragging, findsOneWidget);
          expect(tester.takeException(), isNull);
          expect(tester.getRect(dragging).left, greaterThanOrEqualTo(tester.getRect(loupe).left));
          await g.up();
          await tester.pumpAndSettle();
        }
        await tester.tap(
          find.byTooltip(zh ? '触控方式：触控板模式，轻点更改' : 'Touch mode: Touchpad mode. Tap to change.'),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('touch-mode-direct')), findsOneWidget);
        expect(find.byKey(const ValueKey('touch-mode-touchpad')), findsOneWidget);
        expect(find.byKey(const ValueKey('touch-mode-workspace')), findsNothing);
      });
    }
  });
}
