import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/brand_bricks.dart';
import 'package:kubedesk_desktop/features/session/session_load_watch.dart';
import 'package:kubedesk_desktop/features/session/session_loading.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_state_overlay.dart';
import 'package:kubedesk_desktop/features/session/session_streams.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '_harness.dart';

/// A session whose picture comes as images on its own stream.
class _FrameSession extends FakeRemoteSession {
  _FrameSession();

  final _frames = StreamController<ui.Image>.broadcast();

  @override
  Stream<ui.Image>? get frames => _frames.stream;

  void emitFrame(ui.Image image) {
    frame = image;
    _frames.add(image);
  }
}

/// A session that draws into a native texture: it has one from the start, and
/// says nothing about a picture except through its statistics.
class _TextureSession extends FakeRemoteSession {
  _TextureSession({super.state});

  @override
  int? get textureId => 7;

  @override
  SessionStats get currentStats => const SessionStats();
}

class _PresentingSession extends _TextureSession implements SessionFramePresentation {
  final _presented = <int?>{};
  final _presentations = StreamController<void>.broadcast();

  @override
  bool hasPresentedFrame({int? displayId}) => _presented.contains(displayId);

  @override
  Stream<void> get framePresentationChanges => _presentations.stream;

  void present({int? displayId}) {
    _presented.add(displayId);
    _presentations.add(null);
  }

  void replaceTexture(int displayId) {
    _presented.remove(displayId);
    _presentations.add(null);
  }

  @override
  Future<void> close() async {
    if (!_presentations.isClosed) await _presentations.close();
    await super.close();
  }
}

const _sessionConnected = SessionState(SessionStateKind.connected);

SessionLoadProgress _at(
  SessionLoadStage stage, {
  bool reconnecting = false,
  bool approvalSeen = false,
  int? attempt,
}) => SessionLoadProgress(
  stage: stage,
  reconnecting: reconnecting,
  approvalSeen: approvalSeen,
  attempt: attempt,
);

Future<void> _pumpLayer(
  WidgetTester tester,
  SessionLoadProgress? progress, {
  VoidCallback? onCancel,
  Locale locale = const Locale('en'),
  Widget? below,
}) => pumpSession(
  tester,
  Stack(
    fit: StackFit.expand,
    children: [
      ?below,
      SessionLoadingLayer(progress: progress, peerName: 'Office PC', onCancel: onCancel),
    ],
  ),
  locale: locale,
);

void main() {
  group('SessionLoadProgress.of', () {
    SessionLoadProgress? of(SessionStateKind kind, {bool hasPicture = false}) =>
        SessionLoadProgress.of(SessionState(kind), hasPicture: hasPicture);

    test('follows the steps of the connection', () {
      expect(of(SessionStateKind.connecting)!.stage, SessionLoadStage.connecting);
      expect(of(SessionStateKind.authenticating)!.stage, SessionLoadStage.authenticating);
      expect(of(SessionStateKind.waitingApproval)!.stage, SessionLoadStage.approval);
      expect(of(SessionStateKind.connected)!.stage, SessionLoadStage.picture);
    });

    test('has nothing to show for a picture, or for a session that is over', () {
      expect(of(SessionStateKind.connected, hasPicture: true), isNull);
      expect(of(SessionStateKind.closed), isNull);
    });

    test('carries what the page knows', () {
      final progress = SessionLoadProgress.of(
        const SessionState(SessionStateKind.connecting),
        hasPicture: false,
        reconnecting: true,
        approvalSeen: true,
      )!;
      expect(progress.reconnecting, isTrue);
      expect(progress.approvalSeen, isTrue);
    });
  });

  group('SessionLoadWatch', () {
    Future<void> flush(WidgetTester tester) async {
      await tester.pump();
      await tester.pump();
    }

    testWidgets('a frame that is already there counts at once', (tester) async {
      final s = FakeRemoteSession();
      addTearDown(s.close);
      await giveFrame(tester, s);
      final live = SessionLive(s);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(s, live);
      addTearDown(watch.dispose);
      expect(watch.pictureReceived, isTrue);
    });

    testWidgets('waits for a frame, then keeps it', (tester) async {
      final s = _FrameSession();
      addTearDown(s.close);
      final live = SessionLive(s);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(s, live);
      addTearDown(watch.dispose);
      var told = 0;
      watch.addListener(() => told++);
      expect(watch.pictureReceived, isFalse);
      final image = (await tester.runAsync(() => createTestImage(width: 4, height: 4)))!;
      s.emitFrame(image);
      await flush(tester);
      expect(watch.pictureReceived, isTrue);
      expect(told, 1);
    });

    testWidgets('a texture says nothing until the statistics show decoded frames', (
      tester,
    ) async {
      final s = _TextureSession();
      addTearDown(s.close);
      final live = SessionLive(s);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(s, live);
      addTearDown(watch.dispose);
      expect(watch.pictureReceived, isFalse);
      s.emitStats(const SessionStats(rttMs: 20, bytesReceived: 4000));
      await flush(tester);
      expect(watch.pictureReceived, isFalse, reason: 'traffic is not a picture');
      s.emitStats(const SessionStats(fps: 24, codec: 'H264', decodeMs: 3));
      await flush(tester);
      expect(watch.pictureReceived, isTrue);
      // It stays once seen, also when the frame rate falls to nothing (a still screen).
      s.emitStats(const SessionStats(codec: 'H264'));
      await flush(tester);
      expect(watch.pictureReceived, isTrue);
    });

    testWidgets('losing the session starts over, and says so', (tester) async {
      final s = _TextureSession();
      addTearDown(s.close);
      final live = SessionLive(s);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(s, live);
      addTearDown(watch.dispose);
      s.emitStats(const SessionStats(fps: 30));
      await flush(tester);
      expect(watch.pictureReceived, isTrue);
      expect(watch.reconnecting, isFalse);

      s.emitState(const SessionState(SessionStateKind.connecting));
      await flush(tester);
      expect(watch.pictureReceived, isFalse);
      expect(watch.reconnecting, isTrue);
      s.emitState(const SessionState(SessionStateKind.waitingApproval));
      await flush(tester);
      expect(watch.approvalSeen, isTrue);

      // The session reports it is back with fresh statistics: no picture yet.
      s.emitStats(const SessionStats());
      s.emitState(_sessionConnected);
      await flush(tester);
      expect(watch.pictureReceived, isFalse);
      expect(watch.reconnecting, isTrue);

      s.emitStats(const SessionStats(fps: 12));
      await flush(tester);
      expect(watch.pictureReceived, isTrue);
      expect(watch.reconnecting, isFalse);
      expect(watch.approvalSeen, isFalse);
    });

    testWidgets('a first connection is not a reconnection', (tester) async {
      final s = _TextureSession(state: const SessionState(SessionStateKind.connecting));
      addTearDown(s.close);
      final live = SessionLive(s);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(s, live);
      addTearDown(watch.dispose);
      s.emitState(const SessionState(SessionStateKind.authenticating));
      await flush(tester);
      expect(watch.reconnecting, isFalse);
      s.emitState(_sessionConnected);
      await flush(tester);
      expect(watch.reconnecting, isFalse);
    });
  });

  group('SessionLoadingView', () {
    testWidgets('says what goes on at every step, and marks the step', (tester) async {
      await _pumpLayer(tester, _at(SessionLoadStage.connecting));
      expect(find.text('Connecting to Office PC'), findsOneWidget);
      expect(find.text('Looking for Office PC and opening a route to it…'), findsOneWidget);
      // Without an approval there are three steps.
      expect(find.text('Reach device'), findsOneWidget);
      expect(find.text('Secure link'), findsOneWidget);
      expect(find.text('Screen'), findsOneWidget);
      expect(find.text('Approval'), findsNothing);

      await _pumpLayer(tester, _at(SessionLoadStage.authenticating));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Setting up an encrypted link'), findsOneWidget);

      await _pumpLayer(tester, _at(SessionLoadStage.approval));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('Waiting for Office PC to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      expect(find.text('Approval'), findsOneWidget);

      await _pumpLayer(tester, _at(SessionLoadStage.picture, approvalSeen: true));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Connected and encrypted. Bringing up the screen…'), findsOneWidget);
      expect(find.text('Approval'), findsOneWidget);
    });

    testWidgets('a restored session says so', (tester) async {
      await _pumpLayer(tester, _at(SessionLoadStage.connecting, reconnecting: true));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Reconnecting to Office PC'), findsOneWidget);
      expect(find.text('The link was interrupted. Getting back to Office PC…'), findsOneWidget);
      expect(find.text('Connecting to Office PC'), findsNothing);
    });

    testWidgets('a dropped link has no steps and keeps the attempt count', (tester) async {
      await _pumpLayer(tester, _at(SessionLoadStage.link, reconnecting: true, attempt: 3));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Network unstable, reconnecting… (attempt 3)'), findsOneWidget);
      expect(
        find.text('The picture carries on by itself once the connection recovers.'),
        findsOneWidget,
      );
      expect(find.text('Secure link'), findsNothing);
    });

    testWidgets('Chinese texts render', (tester) async {
      await _pumpLayer(tester, _at(SessionLoadStage.picture), locale: const Locale('zh'));
      expect(find.text('正在连接 Office PC'), findsOneWidget);
      expect(find.text('连接已建立并已加密，正在调取对方的屏幕…'), findsOneWidget);
      expect(find.text('获取画面'), findsOneWidget);
    });

    group('a step that takes long', () {
      final since = DateTime(2026, 12, 1, 10);
      var now = since;

      setUp(() {
        now = since;
        SecondClock.source = () => now;
      });
      tearDown(() => SecondClock.source = DateTime.now);

      Future<void> wait(WidgetTester tester, int seconds) async {
        now = since.add(Duration(seconds: seconds));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 400));
      }

      testWidgets('says why, with the time, and offers to give up', (tester) async {
        var cancelled = 0;
        await _pumpLayer(tester, _at(SessionLoadStage.connecting), onCancel: () => cancelled++);
        await wait(tester, 5);
        expect(find.byKey(const ValueKey('session-loading-slow')), findsNothing);
        await wait(tester, 9);
        expect(find.byKey(const ValueKey('session-loading-slow')), findsOneWidget);
        expect(find.textContaining('moving to a relay route'), findsOneWidget);
        expect(find.text('9 s so far'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('session-loading-cancel')));
        expect(cancelled, 1);
      });

      testWidgets('each step has its own wait and its own words', (tester) async {
        await _pumpLayer(tester, _at(SessionLoadStage.approval, approvalSeen: true));
        await wait(tester, 12);
        // The other side is given longer to answer.
        expect(find.byKey(const ValueKey('session-loading-slow')), findsNothing);
        await wait(tester, 21);
        expect(find.textContaining('hidden behind other windows'), findsOneWidget);

        // The step that follows starts counting from where the clock is.
        await _pumpLayer(tester, _at(SessionLoadStage.picture));
        await wait(tester, 21 + 7);
        expect(find.textContaining('locked, asleep or busy preparing its screen'), findsOneWidget);
      });

      testWidgets('a new step starts counting again', (tester) async {
        await _pumpLayer(tester, _at(SessionLoadStage.connecting));
        await wait(tester, 10);
        expect(find.byKey(const ValueKey('session-loading-slow')), findsOneWidget);
        await tester.pumpWidget(
          SessionHarness(
            child: SessionLoadingLayer(
              progress: _at(SessionLoadStage.authenticating),
              peerName: 'Office PC',
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const ValueKey('session-loading-slow')), findsNothing);
      });

      testWidgets('a restored session blames the other side, not the picture', (tester) async {
        await _pumpLayer(tester, _at(SessionLoadStage.link, reconnecting: true));
        await wait(tester, 11);
        expect(find.textContaining('Still trying to reach Office PC'), findsOneWidget);
      });
    });
  });

  group('SessionLoadingLayer', () {
    testWidgets('takes its leave softly, without ever taking the pointer', (tester) async {
      var taps = 0;
      await _pumpLayer(
        tester,
        _at(SessionLoadStage.picture),
        below: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox.expand(),
        ),
      );
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      // The screen covers the picture, but the pointer goes through to it: also
      // over the bricks and the words.
      await tester.tapAt(const Offset(100, 100));
      expect(taps, 1);
      await tester.tapAt(const Offset(500, 250));
      expect(taps, 2);

      await _pumpLayer(
        tester,
        null,
        below: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox.expand(),
        ),
      );
      // Still there while it fades, and the picture under it already works.
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      await tester.tapAt(const Offset(100, 100));
      expect(taps, 3);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
    });

    testWidgets('over a picture it fades in, over nothing it is just there', (tester) async {
      double opacity() => tester
          .widget<Opacity>(
            find
                .descendant(of: find.byType(SessionLoadingLayer), matching: find.byType(Opacity))
                .first,
          )
          .opacity;
      await _pumpLayer(tester, _at(SessionLoadStage.picture));
      expect(opacity(), 1);
      await _pumpLayer(tester, null);
      await tester.pump(const Duration(milliseconds: 300));
      await _pumpLayer(tester, _at(SessionLoadStage.link, reconnecting: true));
      expect(opacity(), lessThan(0.1));
      await tester.pump(const Duration(milliseconds: 300));
      expect(opacity(), 1);
    });

    testWidgets('comes back after it left', (tester) async {
      await _pumpLayer(tester, _at(SessionLoadStage.picture));
      await _pumpLayer(tester, null);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
      await _pumpLayer(tester, _at(SessionLoadStage.connecting, reconnecting: true));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
    });
  });

  group('in small windows', () {
    final since = DateTime(2026, 12, 1, 10);
    var now = since;

    setUp(() {
      now = since;
      SecondClock.source = () => now;
    });
    tearDown(() => SecondClock.source = DateTime.now);

    for (final size in const [Size(320, 480), Size(480, 300), Size(700, 420), Size(1600, 1000)]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('fits ${size.width.round()}x${size.height.round()} in $locale', (tester) async {
          await pumpSession(
            tester,
            SessionLoadingLayer(
              progress: _at(SessionLoadStage.approval, approvalSeen: true),
              peerName: 'A rather long name of a computer in the design department',
              onCancel: () {},
            ),
            size: size,
            locale: locale,
          );
          now = since.add(const Duration(seconds: 40));
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byKey(const ValueKey('session-loading-cancel')), findsOneWidget);
          // No overflow, no exception: what does not fit is drawn smaller.
          expect(tester.takeException(), isNull);
          final box = tester.getRect(find.byKey(const ValueKey('session-loading-cancel')));
          expect((Offset.zero & size).inflate(0.5).contains(box.topLeft), isTrue);
          expect((Offset.zero & size).inflate(0.5).contains(box.bottomRight), isTrue);
        });
      }
    }
  });

  group('SessionStateOverlay with the loading screen', () {
    Future<void> pump(
      WidgetTester tester,
      SessionState state, {
      bool hasPicture = false,
      SessionLoadOptions options = const SessionLoadOptions(),
    }) => pumpSession(
      tester,
      SessionStateOverlay(
        state: state,
        peerName: 'Office PC',
        hasPicture: hasPicture,
        loading: options,
      ),
    );

    testWidgets('an ended session shows the card, not the loading screen', (tester) async {
      await pump(tester, const SessionState(SessionStateKind.connecting));
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      await pump(
        tester,
        const SessionState(SessionStateKind.closed, closeReason: KdErrorCode.timeout),
      );
      // At once, not after a fade: it must not hide the reason.
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
      expect(find.text('The other side did not respond in time.'), findsOneWidget);
    });

    testWidgets('the picture takes the screen away', (tester) async {
      await pump(tester, _sessionConnected);
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      await pump(tester, _sessionConnected, hasPicture: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
    });

    testWidgets('cancel comes from the page', (tester) async {
      var cancelled = 0;
      final since = DateTime(2026, 12, 1, 10);
      var now = since;
      SecondClock.source = () => now;
      addTearDown(() => SecondClock.source = DateTime.now);
      await pump(
        tester,
        const SessionState(SessionStateKind.waitingApproval),
        options: SessionLoadOptions(onCancel: () => cancelled++, approvalSeen: true),
      );
      now = since.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('session-loading-cancel')));
      expect(cancelled, 1);
    });
  });

  group('SessionPage', () {
    testWidgets('an explicit first frame starts fading on the next paint, without statistics', (
      tester,
    ) async {
      final session = _PresentingSession();
      addTearDown(session.close);
      await pumpSession(tester, SessionPage(session: session), controls: FakeWindowControls());
      final loader = find.byType(SessionLoadingLayer);
      final overlay = find.descendant(of: loader, matching: find.byType(IgnorePointer)).first;
      expect(tester.widget<IgnorePointer>(overlay).ignoring, isFalse);
      session.emitStats(const SessionStats(fps: 30, codec: 'H264', decodeMs: 2));
      session.present(displayId: 2);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<IgnorePointer>(overlay).ignoring, isFalse);

      session.present();
      await tester.pump();
      await tester.pump();
      expect(tester.widget<IgnorePointer>(overlay).ignoring, isTrue);
      expect(find.byType(SessionLoadingView), findsOneWidget);
      final opacity = find.descendant(of: loader, matching: find.byType(Opacity)).first;
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.widget<Opacity>(opacity).opacity, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SessionLoadingView), findsNothing);
    });

    testWidgets('one display does not take another display out of loading', (tester) async {
      final session = _PresentingSession();
      addTearDown(session.close);
      final live = SessionLive(session);
      addTearDown(live.dispose);
      final first = SessionLoadWatch(session, live, displayId: 1);
      final second = SessionLoadWatch(session, live, displayId: 2);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      session.present(displayId: 1);
      await tester.pump();
      expect(first.pictureReceived, isTrue);
      expect(second.pictureReceived, isFalse);
      session.present(displayId: 2);
      await tester.pump();
      expect(second.pictureReceived, isTrue);
    });

    testWidgets('a display that showed its first frame stays out of loading on resubscribe', (
      tester,
    ) async {
      final session = _PresentingSession();
      addTearDown(session.close);
      final live = SessionLive(session);
      addTearDown(live.dispose);
      final watch = SessionLoadWatch(session, live, displayId: 2);
      addTearDown(watch.dispose);
      expect(watch.pictureReceived, isFalse);

      session.present(displayId: 2);
      await tester.pump();
      expect(watch.pictureReceived, isTrue);

      session.replaceTexture(2);
      await tester.pump();
      expect(watch.pictureReceived, isTrue);

      session.emitState(const SessionState(SessionStateKind.connecting));
      await tester.pump();
      expect(watch.pictureReceived, isFalse);
      expect(watch.reconnecting, isTrue);
    });

    testWidgets('a texture session shows the loading screen until the first frames', (
      tester,
    ) async {
      final s = _TextureSession();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      expect(find.text('Connected and encrypted. Bringing up the screen…'), findsOneWidget);

      s.emitStats(const SessionStats(fps: 30, codec: 'H264', decodeMs: 2));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
    });

    testWidgets('a session that is connecting shows its steps, and goes on to the picture', (
      tester,
    ) async {
      final s = FakeRemoteSession(state: const SessionState(SessionStateKind.waitingApproval));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(
        find.text('Waiting for Office PC to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      s.emitState(_sessionConnected);
      await giveFrame(tester, s);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
    });

    testWidgets('a session that was up and loses its connection says it reconnects', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
      s.emitState(const SessionState(SessionStateKind.connecting));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Reconnecting to Office PC'), findsOneWidget);
    });

    testWidgets('an ended session shows the reason over the loading screen', (tester) async {
      final s = _TextureSession();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-loading')), findsOneWidget);
      s.emitState(const SessionState(SessionStateKind.closed, closeReason: KdErrorCode.timeout));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('session-loading')), findsNothing);
      expect(find.text('The other side did not respond in time.'), findsOneWidget);
    });

    testWidgets('cancelling while waiting ends the session', (tester) async {
      final since = DateTime(2026, 12, 1, 10);
      var now = since;
      SecondClock.source = () => now;
      addTearDown(() => SecondClock.source = DateTime.now);
      final s = _TextureSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      now = since.add(const Duration(seconds: 12));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('session-loading-cancel')));
      await tester.pump();
      expect(s.log, contains('close'));
    });
  });

  group('BrickChoreography', () {
    const cell = 12.0;

    test('every shape is made of 25 bricks that do not overlap', () {
      for (final glyph in BrickGlyph.values) {
        final slots = BrickLayout.of(glyph).slots;
        expect(slots, hasLength(25), reason: '$glyph');
        final seen = {for (final s in slots) '${s.dx},${s.dy}'};
        expect(seen, hasLength(25), reason: '$glyph has bricks on top of each other');
      }
    });

    test('the K and its pointer are centred on the plate', () {
      final slots = BrickLayout.of(BrickGlyph.mark).slots;
      final left = slots.map((s) => s.dx - 0.5).reduce((a, b) => a < b ? a : b);
      final top = slots.map((s) => s.dy - 0.5).reduce((a, b) => a < b ? a : b);
      // The pointer reaches 3.75 bricks right and 4.5 bricks down from the centre.
      expect(left, -3.75);
      expect(top, -4.5);
    });

    test('the bricks fall in, land where the K is, and the pointer follows', () {
      final dance = BrickChoreography(cell: cell);
      final slots = BrickLayout.of(BrickGlyph.mark).slots;
      for (var i = 0; i < 25; i++) {
        // Before they land they are above the plate.
        expect(dance.frameOf(i, 0).y, lessThan(-cell * 7));
        final landed = dance.frameOf(i, 1.5);
        expect(landed.x, closeTo(slots[i].dx * cell, 0.001));
        expect(landed.y, closeTo(slots[i].dy * cell, 0.001));
        expect(landed.turn % 360, 0);
      }
      expect(dance.pointerAt(0).opacity, 0);
      expect(dance.pointerAt(1.5).opacity, 1);
      expect(dance.pointerAt(1.5).scale, closeTo(1, 0.001));
    });

    test('they fly on from wherever they are, and settle in the new shape', () {
      final dance = BrickChoreography(cell: cell);
      dance.flyTo(1.5, BrickGlyph.lock);
      final slots = BrickLayout.of(BrickGlyph.lock).slots;
      final before = BrickChoreography(cell: cell);
      for (var i = 0; i < 25; i++) {
        // The first moment of the flight is where the brick was.
        expect(
          dance.frameOf(i, 1.5).x,
          closeTo(before.frameOf(i, 1.5).x, 0.001),
          reason: 'brick $i jumped at take off',
        );
        final home = dance.frameOf(i, 4);
        expect(home.x, closeTo(slots[i].dx * cell, 0.001));
        expect(home.y, closeTo(slots[i].dy * cell, 0.001));
        expect(home.turn % 360, 0);
      }
    });

    test('a flight that is cut short carries on from the middle of it', () {
      final dance = BrickChoreography(cell: cell)..flyTo(1.5, BrickGlyph.server);
      final middle = [for (var i = 0; i < 25; i++) dance.frameOf(i, 1.8)];
      dance.flyTo(1.8, BrickGlyph.monitor);
      for (var i = 0; i < 25; i++) {
        final frame = dance.frameOf(i, 1.8);
        expect(frame.x, closeTo(middle[i].x, 0.001));
        expect(frame.y, closeTo(middle[i].y, 0.001));
      }
      final slots = BrickLayout.of(BrickGlyph.monitor).slots;
      expect(dance.frameOf(3, 5).x, closeTo(slots[3].dx * cell, 0.001));
    });

    test('the pointer leaves once and does not come back for the next shape', () {
      final dance = BrickChoreography(cell: cell)..flyTo(1.5, BrickGlyph.server);
      expect(dance.pointerAt(1.5).opacity, 1);
      expect(dance.pointerAt(1.9).opacity, 0);
      dance.flyTo(4, BrickGlyph.monitor);
      expect(dance.pointerAt(4).opacity, 0);
      expect(dance.pointerAt(4.2).opacity, 0);
    });

    test('settled bricks are at rest', () {
      final dance = BrickChoreography.settled(cell, BrickGlyph.monitor);
      final slots = BrickLayout.of(BrickGlyph.monitor).slots;
      for (var i = 0; i < 25; i++) {
        for (final t in [0.0, 3.0, 40.0]) {
          final frame = dance.frameOf(i, t);
          expect(frame.x, closeTo(slots[i].dx * cell, 0.001));
          expect(frame.squashY, 1);
          expect(frame.glow, 0);
        }
      }
      expect(dance.pointerAt(1).opacity, 0);
    });
  });

  group('BrickLoader', () {
    testWidgets('plays while it is shown and is gone without leaving a timer', (tester) async {
      await pumpSession(
        tester,
        const Center(child: BrickLoader(glyph: BrickGlyph.monitor)),
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with animations off it shows the shape and stays still', (tester) async {
      await pumpSession(
        tester,
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Center(child: BrickLoader(glyph: BrickGlyph.server)),
        ),
      );
      // Nothing is scheduled, so everything settles at once.
      await tester.pumpAndSettle();
    });
  });
}
