import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';
import '_touch_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

final _bar = find.byType(RemoteScrollBar);
final _up = find.byKey(const ValueKey('scroll-arrow-up'));
final _down = find.byKey(const ValueKey('scroll-arrow-down'));
final _track = find.byKey(const ValueKey('scroll-track'));

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  double textScale = 1,
  bool dark = false,
  bool zh = false,
  MockRemoteSession? session,
}) async {
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  skipSessionCoach();
  final s =
      session ??
      MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
  await pumpMobileApp(
    tester,
    SessionPage(session: s),
    size: size,
    textScale: textScale,
    prefs: prefs,
    settings: AppSettings(
      serverAddress: kTestServer,
      theme: dark ? ThemeSetting.dark : ThemeSetting.light,
      language: zh ? LanguageSetting.zh : LanguageSetting.en,
    ),
  );
  return s;
}

List<String> _inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

List<String> _phases(MockRemoteSession s) => [
  for (final e in s.debugScrollEvents)
    e.phase?.name ?? (e.momentum == null ? 'plain' : 'glide-${e.momentum!.name}'),
];

double _sumY(MockRemoteSession s) => s.debugScrollEvents.fold(0.0, (a, e) => a + e.dy);

void main() {
  setUp(resetSessionCoach);

  group('the bar by itself', () {
    late TouchEngine engine;

    /// Like testWidgets, and lets go of everything at the end: the engine has a
    /// timer of its own that would still be pending when the test is over.
    void barTest(String name, Future<void> Function(WidgetTester tester) body) {
      testWidgets(name, (tester) async {
        await body(tester);
        engine.cancelAll();
      });
    }

    Future<void> pumpBar(WidgetTester tester, double height) async {
      engine = TouchEngine(view: newView(), sink: RecordingSink(), config: plain);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              height: height,
              child: RemoteScrollBar(controller: engine.scrollBar),
            ),
          ),
        ),
      );
    }

    barTest('is 24 wide and fills the height it is given, arrows at both ends', (
      tester,
    ) async {
      await pumpBar(tester, 500);
      final bar = tester.getRect(_bar);
      expect(bar.width, kScrollBarWidth);
      expect(bar.width, 24);
      expect(bar.height, 500);
      expect(bar.right, 390);
      expect(tester.getRect(_up).top, bar.top);
      expect(tester.getRect(_down).bottom, bar.bottom);
      expect(tester.getRect(_track).height, 500 - 2 * kScrollArrowHeight);
    });

    barTest('the arrows take a touch over 44 pixels of height', (tester) async {
      await pumpBar(tester, 500);
      expect(kScrollArrowHeight, greaterThanOrEqualTo(44));
      expect(tester.getRect(_up).height, greaterThanOrEqualTo(44));
      expect(tester.getRect(_down).height, greaterThanOrEqualTo(44));
      // A touch at the far end of the area still presses the arrow.
      final r = tester.getRect(_up);
      final g = await tester.startGesture(Offset(r.center.dx, r.bottom - 1));
      await tester.pump();
      expect(engine.scrollBar.active, isTrue);
      await g.up();
      await tester.pump(ms(600));
    });

    barTest('hides itself when the height is too little to use', (tester) async {
      await pumpBar(tester, 120);
      expect(_up, findsNothing);
      expect(_track, findsNothing);
      await pumpBar(tester, 200);
      expect(_up, findsOneWidget);
    });

    barTest('names its parts for a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpBar(tester, 500);
      expect(find.bySemanticsLabel('Scroll up'), findsOneWidget);
      expect(find.bySemanticsLabel('Scroll down'), findsOneWidget);
      expect(find.bySemanticsLabel('Scroll bar'), findsOneWidget);
      handle.dispose();
    });
  });

  group('on the page', () {
    final looks = <(String, Size, double, bool, bool)>[
      ('phone, light, English', kPhone, 1, false, false),
      ('small phone, dark, Chinese, large text', const Size(320, 568), 1.3, true, true),
      ('landscape, dark', kPhoneLandscape, 1, true, false),
      ('small landscape, large text', const Size(640, 360), 1.3, false, false),
    ];
    for (final (name, size, scale, dark, zh) in looks) {
      testWidgets('lies along the right edge, clear of the toolbar: $name', (tester) async {
        await _pump(tester, size: size, textScale: scale, dark: dark, zh: zh);
        expect(tester.takeException(), isNull);
        expect(_bar, findsOneWidget);
        final bar = tester.getRect(_bar);
        expect(bar.width, 24);
        expect(bar.right, size.width, reason: 'against the right edge of the screen');
        expect(bar.top, greaterThanOrEqualTo(0));
        expect(tester.getRect(_up).height, greaterThanOrEqualTo(44));
        expect(tester.getRect(_down).height, greaterThanOrEqualTo(44));
        expect(tester.getRect(_track).height, greaterThan(40));
        // Above the toolbar, never under it.
        final toolbar = tester.getRect(find.byTooltip(zh ? '隐藏工具条' : 'Hide toolbar'));
        expect(bar.bottom, lessThanOrEqualTo(toolbar.top), reason: 'the arrow below is reachable');
      });
    }

    testWidgets('stays where it is when the picture is moved and zoomed', (tester) async {
      await _pump(tester);
      final bar = tester.getRect(_bar);
      final a = await tester.startGesture(const Offset(165, 380), pointer: 1);
      final b = await tester.startGesture(const Offset(225, 380), pointer: 2);
      await a.moveBy(const Offset(-40, 0));
      await b.moveBy(const Offset(40, 0));
      await a.moveBy(const Offset(-20, 60));
      await b.moveBy(const Offset(-20, 60));
      await a.up();
      await b.up();
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsOneWidget, reason: 'the picture moved');
      expect(tester.getRect(_bar), bar);
    });

    testWidgets('keeps clear of the key panel when it is open', (tester) async {
      await _pump(tester, size: kPhoneLandscape);
      final before = tester.getRect(_bar);
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      final bar = tester.getRect(_bar);
      expect(bar.bottom, lessThan(before.bottom));
      expect(tester.takeException(), isNull);
      // The panel is below the bar.
      final panel = tester.getRect(find.byTooltip('Hide special keys'));
      expect(bar.bottom, lessThanOrEqualTo(panel.top));
    });

    testWidgets('is there in direct tap mode as well', (tester) async {
      await _pump(tester, mode: TouchMode.direct);
      expect(_bar, findsOneWidget);
    });

    testWidgets('is not there while the phone can only watch', (tester) async {
      final s = await _pump(tester);
      expect(_bar, findsOneWidget);
      await s.setViewOnly(true);
      await tester.pump();
      expect(_bar, findsNothing);
      await s.setViewOnly(false);
      await tester.pump();
      expect(_bar, findsOneWidget);
    });

    testWidgets('dragging the track scrolls with phases and does not touch the picture', (
      tester,
    ) async {
      final s = await _pump(tester);
      final track = tester.getRect(_track);
      final g = await tester.startGesture(Offset(track.center.dx, track.center.dy));
      await g.moveBy(const Offset(0, 30));
      await g.moveBy(const Offset(0, 30));
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(_phases(s).first, 'began');
      expect(_phases(s).where((p) => p == 'changed').length, greaterThanOrEqualTo(2));
      expect(_phases(s).contains('ended'), isTrue);
      // The finger went down, the view goes down.
      expect(_sumY(s), greaterThan(0));
      expect(_inputs(s).where((l) => l.startsWith('button')), isEmpty);
      expect(_inputs(s).first, isNot(startsWith('button')));
      await tester.pumpAndSettle();
    });

    testWidgets('dragging sideways scrolls sideways', (tester) async {
      final s = await _pump(tester);
      final track = tester.getRect(_track);
      final g = await tester.startGesture(track.center);
      await g.moveBy(const Offset(-30, 1));
      await g.moveBy(const Offset(-30, 0));
      await g.up();
      await tester.pump();
      final events = s.debugScrollEvents.where((e) => e.phase?.name == 'changed');
      expect(events.every((e) => e.dy == 0 && e.dx < 0), isTrue);
    });

    testWidgets('a quick flick glides on until it stops by itself', (tester) async {
      final s = await _pump(tester);
      final track = tester.getRect(_track);
      final g = await tester.startGesture(track.center - const Offset(0, 100));
      for (var i = 1; i <= 6; i++) {
        await g.moveBy(const Offset(0, 14), timeStamp: ms(16 * i));
      }
      await g.up(timeStamp: ms(16 * 6 + 8));
      for (var i = 0; i < 300 && _phases(s).last != 'glide-ended'; i++) {
        await tester.pump(ms(16));
      }
      expect(_phases(s), contains('glide-began'));
      expect(_phases(s).last, 'glide-ended');
    });

    testWidgets('a tap of the lower arrow scrolls about three lines down, the upper one up', (
      tester,
    ) async {
      final s = await _pump(tester);
      await tester.tap(_down);
      await tester.pump(ms(600));
      expect(_phases(s).first, 'began');
      expect(_phases(s).last, 'ended');
      expect(_sumY(s), closeTo(120, 1e-6));
      s.debugScrollEvents.length; // read only
      await tester.tap(_up);
      await tester.pump(ms(600));
      expect(_sumY(s), closeTo(0, 1e-6));
      expect(_inputs(s).where((l) => l.startsWith('button')), isEmpty);
    });

    testWidgets('an arrow held down keeps scrolling, faster and faster, until let go', (
      tester,
    ) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(tester.getCenter(_down));
      await tester.pump(ms(300));
      expect(s.debugScrollEvents, isEmpty);
      await tester.pump(ms(200));
      expect(_phases(s).first, 'began');
      await tester.pump(ms(1500));
      final dys = [for (final e in s.debugScrollEvents) e.dy];
      expect(dys.where((d) => d > 0).length, greaterThan(20));
      expect(dys.last, greaterThan(dys[2]), reason: 'it picks up speed');
      await g.up();
      await tester.pump();
      expect(_phases(s).last, 'ended');
      final count = s.debugScrollEvents.length;
      await tester.pump(ms(500));
      expect(s.debugScrollEvents.length, count);
    });

    testWidgets('a touch of the bar is no tap on the picture', (tester) async {
      final s = await _pump(tester);
      final track = tester.getRect(_track);
      await tester.tapAt(track.center);
      await tester.pump(ms(500));
      expect(_inputs(s), isEmpty);
      expect(s.debugScrollEvents, isEmpty);
    });

    testWidgets('sends nothing when the other side allows no input', (tester) async {
      final s = await _pump(tester);
      await s.setViewOnly(true);
      await tester.pump();
      expect(s.debugScrollEvents, isEmpty);
    });
  });
}
