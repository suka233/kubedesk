// Whether the first picture of a window of a remote app has come, and whether its stream failed.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_first_picture.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_late_pictures.dart';

const _stream = 7;

class _Rig {
  _Rig(this.session, {this.stream = _stream}) : stats = ValueNotifier(const SessionStats()) {
    tracker = AppWindowFirstPicture(session: session, stats: stats)..follow(stream);
    tracker.addListener(() => changes++);
  }

  final LateMac session;
  final int stream;
  final ValueNotifier<SessionStats> stats;
  late final AppWindowFirstPicture tracker;
  int changes = 0;

  void dispose() {
    tracker.dispose();
    stats.dispose();
  }
}

_Rig _rig() {
  final session = LateMac();
  addTearDown(session.close);
  final rig = _Rig(session);
  addTearDown(rig.dispose);
  return rig;
}

Future<ui.Image> _image(WidgetTester tester) async => (await tester.runAsync(() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 2, 2), ui.Paint());
  return recorder.endRecording().toImage(2, 2);
}))!;

void main() {
  group('the first picture', () {
    testWidgets('is not there until something says it is', (tester) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(fps: 30);
      await tester.pump();
      expect(rig.tracker.shown, isFalse);
      expect(rig.tracker.failure, isNull);
      expect(rig.changes, 0);
    });

    testWidgets('comes when the statistics have a decoded frame size of the stream', (
      tester,
    ) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(displayFrameSizes: {_stream + 1: ui.Size(10, 10)});
      expect(rig.tracker.shown, isFalse, reason: 'the frame is of another stream');
      rig.stats.value = const SessionStats(displayFrameSizes: {_stream: ui.Size(800, 600)});
      expect(rig.tracker.shown, isTrue);
      expect(rig.changes, 1);
    });

    testWidgets('comes when the stream is decoded at a rate', (tester) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(displayFps: {_stream: 0});
      expect(rig.tracker.shown, isFalse);
      rig.stats.value = const SessionStats(displayFps: {_stream: 12});
      expect(rig.tracker.shown, isTrue);
    });

    testWidgets('comes when the texture presents a frame, before the statistics say so', (
      tester,
    ) async {
      final rig = _rig();
      rig.session.presentFrame(_stream + 1);
      await tester.pump();
      expect(rig.tracker.shown, isFalse, reason: 'another stream presented');
      rig.session.presentFrame(_stream);
      await tester.pump();
      expect(rig.tracker.shown, isTrue);
    });

    testWidgets('comes when a frame of the stream arrives as an image', (tester) async {
      final rig = _rig();
      final image = await _image(tester);
      rig.session.frameArrives(_stream + 1, image);
      await tester.pump();
      expect(rig.tracker.shown, isFalse, reason: 'a frame of another stream');
      rig.session.frameArrives(_stream, image);
      await tester.pump();
      expect(rig.tracker.shown, isTrue);
    });

    testWidgets('is told once, and a window that has had one keeps it', (tester) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(displayFps: {_stream: 30});
      rig.stats.value = const SessionStats(displayFps: {_stream: 31});
      expect(rig.changes, 1);
      // Its stream is replaced, and the window does not go back to waiting.
      rig.tracker.follow(_stream + 5);
      expect(rig.tracker.shown, isTrue);
      rig.stats.value = const SessionStats();
      expect(rig.tracker.shown, isTrue);
    });

    testWidgets('a window that has none looks for the picture of its new stream', (tester) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(displayFps: {_stream + 5: 30});
      expect(rig.tracker.shown, isFalse);
      rig.tracker.follow(_stream + 5);
      expect(rig.tracker.shown, isTrue, reason: 'the new stream had frames already');
    });

    testWidgets('a window with no stream has no picture', (tester) async {
      final rig = _rig();
      rig.tracker.follow(null);
      rig.stats.value = const SessionStats(displayFps: {_stream: 30});
      expect(rig.tracker.shown, isFalse);
    });

    testWidgets('nothing is told after it is disposed of', (tester) async {
      final session = LateMac();
      addTearDown(session.close);
      final stats = ValueNotifier(const SessionStats());
      final tracker = AppWindowFirstPicture(session: session, stats: stats)..follow(_stream);
      tracker.dispose();
      session.simulateDisplayFailure(_stream, 'decode_failed');
      stats.value = const SessionStats(displayFps: {_stream: 30});
      await tester.pump();
      expect(tester.takeException(), isNull);
      stats.dispose();
    });
  });

  group('the failure of the stream', () {
    testWidgets('is the code the session gave, for this stream only', (tester) async {
      final rig = _rig();
      rig.session.simulateDisplayFailure(_stream + 1, 'capture_failed');
      await tester.pump();
      expect(rig.tracker.failure, isNull);
      rig.session.simulateDisplayFailure(_stream, 'decode_failed');
      await tester.pump();
      expect(rig.tracker.failure, 'decode_failed');
      expect(rig.tracker.shown, isFalse);
    });

    testWidgets('ends when the stream recovers', (tester) async {
      final rig = _rig();
      rig.session.simulateDisplayFailure(_stream, 'decode_failed');
      await tester.pump();
      rig.session.simulateDisplayRecovery(_stream + 1);
      await tester.pump();
      expect(rig.tracker.failure, 'decode_failed', reason: 'another stream recovered');
      rig.session.simulateDisplayRecovery(_stream);
      await tester.pump();
      expect(rig.tracker.failure, isNull);
    });

    testWidgets('ends when the person tries again, and is told again if it happens again', (
      tester,
    ) async {
      final rig = _rig();
      rig.session.simulateDisplayFailure(_stream, 'texture_unavailable');
      await tester.pump();
      rig.tracker.retry();
      expect(rig.tracker.failure, isNull);
      rig.session.simulateDisplayFailure(_stream, 'texture_unavailable');
      await tester.pump();
      expect(rig.tracker.failure, 'texture_unavailable');
    });

    testWidgets('ends when the stream is no longer subscribed', (tester) async {
      // The main display of the mock is subscribed, and a stream of that number fails.
      final session = LateMac();
      addTearDown(session.close);
      final main = session.currentDisplays.first.id;
      final rig = _Rig(session, stream: main);
      addTearDown(rig.dispose);
      rig.session.simulateDisplayFailure(main, 'decode_failed');
      await tester.pump();
      expect(rig.tracker.failure, 'decode_failed');
      final other = await rig.session.addVirtualDisplay(width: 800, height: 600);
      await rig.session.subscribeDisplays([other]);
      await tester.pump();
      expect(rig.tracker.failure, isNull);
    });

    testWidgets('is told after the picture was there, and then it recovers', (tester) async {
      final rig = _rig();
      rig.stats.value = const SessionStats(displayFps: {_stream: 30});
      rig.session.simulateDisplayFailure(_stream, 'encode_failed');
      await tester.pump();
      expect(rig.tracker.shown, isTrue);
      expect(rig.tracker.failure, 'encode_failed');
      rig.session.simulateDisplayRecovery(_stream);
      await tester.pump();
      expect(rig.tracker.failure, isNull);
    });

    testWidgets('does not carry over to another stream', (tester) async {
      final rig = _rig();
      rig.session.simulateDisplayFailure(_stream, 'decode_failed');
      await tester.pump();
      rig.tracker.follow(_stream + 5);
      expect(rig.tracker.failure, isNull);
    });
  });

  group('what is said of a failure', () {
    test('it speaks of the window, not of a display, for every code', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      const codes = [
        'display_not_found',
        'capture_failed',
        'encode_failed',
        'decode_failed',
        'texture_unavailable',
        'something_new',
      ];
      final said = <String>{};
      for (final code in codes) {
        final english = appWindowFailureText(en, code);
        final chinese = appWindowFailureText(zh, code);
        expect(english, contains('window'), reason: code);
        expect(english, isNot(contains('display')), reason: code);
        expect(chinese, contains('窗口'), reason: code);
        expect(chinese, isNot(contains('显示器')), reason: code);
        said.add(english);
      }
      expect(said, hasLength(codes.length), reason: 'each code has words of its own');
    });
  });
}
