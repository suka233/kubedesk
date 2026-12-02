import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_codec.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/codec_memory.dart';

import '_harness.dart';

/// A mock session that writes down the codecs it was asked for, and can offer
/// other codecs than the mock does, or refuse the request.
class _Session extends MockRemoteSession {
  _Session({
    super.options = const MockOptions.test(),
    VideoCodec preferred = VideoCodec.auto,
    this._offered,
    this.fail = false,
  }) : super(
         sessionId: 'codec-1',
         peerId: 'office-pc',
         peerName: 'Office PC',
         peerPlatform: DevicePlatform.windows,
         preferredVideoCodec: preferred,
       );

  final List<VideoCodec>? _offered;
  final bool fail;

  /// The codecs asked for, in order.
  final List<VideoCodec> asked = [];

  @override
  List<VideoCodec> get availableVideoCodecs => _offered ?? super.availableVideoCodecs;

  @override
  Future<VideoCodecSwitchResult> setPreferredVideoCodec(VideoCodec codec) {
    asked.add(codec);
    if (fail) throw const KdError('network', 'The request did not go out');
    return super.setPreferredVideoCodec(codec);
  }
}

/// A session whose picture keeps its codec whatever is asked for, as when the
/// other computer cannot use the codec that was chosen.
class _StuckSession extends _Session {
  final _stats = StreamController<SessionStats>.broadcast();

  static const _vp9 = SessionStats(fps: 30, bitrateKbps: 4200, rttMs: 18, codec: 'VP9');

  @override
  SessionStats get currentStats => _vp9;

  @override
  Stream<SessionStats> get stats => _stats.stream;
}

Future<void> _pump(WidgetTester tester, RemoteSession session, {Locale? locale}) async {
  addTearDown(session.close);
  await pumpSession(
    tester,
    SessionPage(session: session),
    controls: FakeWindowControls(),
    locale: locale ?? const Locale('en'),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 350));
}

/// Opens the quality menu and its codec entry.
Future<void> _openCodecs(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.speed_rounded));
  await _settle(tester);
  await tester.tap(find.byKey(const ValueKey('codec-menu')));
  await _settle(tester);
}

Finder _item(VideoCodec codec) => find.byKey(ValueKey('codec-item-${codec.name}'));

Finder _ticked(VideoCodec codec) =>
    find.descendant(of: _item(codec), matching: find.byIcon(Icons.check_rounded));

String _status(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('codec-status'))).data!;

Future<void> _pick(WidgetTester tester, VideoCodec codec) async {
  await tester.tap(_item(codec));
  await _settle(tester);
}

void main() {
  tearDown(() => CodecMemory.instance = null);

  group('the choices', () {
    testWidgets('are auto and what both sides support, in a fixed order, and nothing else', (
      tester,
    ) async {
      await _pump(tester, _Session(offered: const [VideoCodec.h264, VideoCodec.vp9]));
      await _openCodecs(tester);
      expect(_item(VideoCodec.auto), findsOneWidget);
      expect(_item(VideoCodec.vp9), findsOneWidget);
      expect(_item(VideoCodec.h264), findsOneWidget);
      expect(_item(VideoCodec.hevc), findsNothing);
      expect(_item(VideoCodec.av1), findsNothing);
      final top = [
        for (final c in [VideoCodec.auto, VideoCodec.vp9, VideoCodec.h264]) c,
      ].map((c) => tester.getTopLeft(_item(c)).dy).toList();
      expect(top, [...top]..sort());
      expect(
        find.descendant(of: _item(VideoCodec.auto), matching: find.text('Auto')),
        findsOneWidget,
      );
      expect(find.text('VP9'), findsOneWidget);
      expect(find.text('H.264'), findsOneWidget);
    });

    testWidgets('use the names of the other computer in Chinese too', (tester) async {
      await _pump(tester, _Session(), locale: const Locale('zh'));
      await _openCodecs(tester);
      expect(
        find.descendant(of: _item(VideoCodec.auto), matching: find.text('自动')),
        findsOneWidget,
      );
      expect(find.text('VP9'), findsOneWidget);
      expect(find.text('H.264'), findsOneWidget);
      expect(find.text('HEVC（H.265）'), findsOneWidget);
    });

    testWidgets('are ticked at auto until one is picked', (tester) async {
      await _pump(tester, _Session());
      await _openCodecs(tester);
      expect(_ticked(VideoCodec.auto), findsOneWidget);
      expect(_ticked(VideoCodec.vp9), findsNothing);
    });

    testWidgets('tick auto where the saved codec is one this connection cannot do', (tester) async {
      // A phone-like session: it cannot take HEVC, so it starts on the next best.
      await _pump(
        tester,
        _Session(
          options: const MockOptions.test(platform: DevicePlatform.android),
          preferred: VideoCodec.hevc,
        ),
      );
      await _openCodecs(tester);
      expect(_item(VideoCodec.hevc), findsNothing);
      expect(_ticked(VideoCodec.auto), findsOneWidget);
      expect(_status(tester), 'Using H.264');
    });

    testWidgets('are absent for a session that has no codecs to choose from', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
      );
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      await tester.tap(find.byIcon(Icons.speed_rounded));
      await _settle(tester);
      expect(find.byKey(const ValueKey('codec-menu')), findsNothing);
      expect(find.text('Balanced'), findsOneWidget);
    });
  });

  group('the codec in use', () {
    testWidgets('is on the entry and tagged in the list', (tester) async {
      await _pump(tester, _Session());
      await _openCodecs(tester);
      expect(_status(tester), 'Using VP9');
      expect(
        find.descendant(of: _item(VideoCodec.vp9), matching: find.text('In use')),
        findsOneWidget,
      );
      expect(find.text('In use'), findsOneWidget);
    });

    testWidgets('is named as the user reads it, HEVC included', (tester) async {
      await _pump(tester, _Session());
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.hevc);
      expect(_status(tester), 'Using HEVC (H.265)');
    });

    test('is read from the name in the statistics', () {
      expect(videoCodecOfStats('H265'), VideoCodec.hevc);
      expect(videoCodecOfStats('h264'), VideoCodec.h264);
      expect(videoCodecOfStats('AV1'), VideoCodec.av1);
      expect(videoCodecOfStats('VP9'), VideoCodec.vp9);
      expect(videoCodecOfStats('VP8'), isNull);
      expect(videoCodecOfStats(''), isNull);
      final l = lookupAppLocalizations(const Locale('en'));
      expect(statsCodecName(l, 'VP8'), 'VP8');
      expect(statsCodecName(l, 'H264'), 'H.264');
      expect(statsCodecName(l, 'H265'), 'HEVC (H.265)');
    });
  });

  group('picking a codec', () {
    testWidgets('asks the session, then waits for the codec in use to change', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(s.asked, [VideoCodec.h264]);
      expect(s.preferredVideoCodec, VideoCodec.h264);
      expect(_ticked(VideoCodec.h264), findsOneWidget);
      expect(_ticked(VideoCodec.auto), findsNothing);
      expect(_status(tester), 'Using H.264');
      // The answer was "sent": nothing to say about the next connection.
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('says that it has not taken over while the codec in use is still the old one', (
      tester,
    ) async {
      await _pump(tester, _StuckSession());
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(_ticked(VideoCodec.h264), findsOneWidget);
      expect(_status(tester), 'H.264 selected, still on VP9');
    });

    testWidgets('does not ask again for what is chosen already', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.auto);
      expect(s.asked, isEmpty);
      await _pick(tester, VideoCodec.h264);
      await _pick(tester, VideoCodec.h264);
      expect(s.asked, [VideoCodec.h264]);
    });

    testWidgets('goes back to auto, which restores the codec the session started with', (
      tester,
    ) async {
      final s = _Session();
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.hevc);
      await _pick(tester, VideoCodec.auto);
      expect(s.asked, [VideoCodec.hevc, VideoCodec.auto]);
      expect(_status(tester), 'Using VP9');
      expect(_ticked(VideoCodec.auto), findsOneWidget);
    });
  });

  group('the answer', () {
    testWidgets('"sent" is not announced', (tester) async {
      await _pump(tester, _Session());
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(
        find.text('The other computer is an older version. This applies on the next connection.'),
        findsNothing,
      );
      expect(find.text('Could not change the codec'), findsNothing);
    });

    testWidgets('"next connection" is a toast, and the entry says so', (tester) async {
      final s = _Session(options: const MockOptions.test(videoCodecSwitch: false));
      await _pump(tester, s);
      await _openCodecs(tester);
      // Nothing can be switched now, so the menu says so before anything is picked.
      expect(
        find.text(
          'The other computer runs an older version. A choice applies on the next connection.',
        ),
        findsOneWidget,
      );
      await _pick(tester, VideoCodec.h264);
      expect(
        find.text('The other computer is an older version. This applies on the next connection.'),
        findsOneWidget,
      );
      expect(_status(tester), 'H.264 selected for the next connection');
      expect(s.currentStats.codec, 'VP9');
      expect(_ticked(VideoCodec.h264), findsOneWidget);
    });

    testWidgets('"next connection" in Chinese', (tester) async {
      final s = _Session(options: const MockOptions.test(videoCodecSwitch: false));
      await _pump(tester, s, locale: const Locale('zh'));
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(find.text('对方版本较旧，下次连接时生效'), findsOneWidget);
      expect(_status(tester), '已选 H.264，下次连接时生效');
    });

    testWidgets('a request that failed is a toast, and nothing is remembered', (tester) async {
      final memory = CodecMemory.instance = CodecMemory();
      final s = _Session(fail: true);
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(find.text('Could not change the codec'), findsOneWidget);
      expect(memory.of('office-pc'), isNull);
      expect(_ticked(VideoCodec.auto), findsOneWidget);
      expect(_status(tester), 'Using VP9');
    });
  });

  group('a single codec to pick from', () {
    testWidgets('is listed all the same, with the reason that there is no other', (tester) async {
      await _pump(tester, _Session(offered: const [VideoCodec.vp9]));
      await _openCodecs(tester);
      expect(_item(VideoCodec.auto), findsOneWidget);
      expect(_item(VideoCodec.vp9), findsOneWidget);
      expect(
        find.text('The other computer supports only this codec, so there is nothing else to pick.'),
        findsOneWidget,
      );
    });

    testWidgets('and not even that one: only auto, with the same reason', (tester) async {
      await _pump(tester, _Session(offered: const []));
      await _openCodecs(tester);
      expect(_item(VideoCodec.auto), findsOneWidget);
      expect(find.byKey(const ValueKey('codec-note')), findsOneWidget);
      expect(_status(tester), 'Using VP9');
    });

    testWidgets('has no such note where there is a choice', (tester) async {
      await _pump(tester, _Session());
      await _openCodecs(tester);
      expect(find.byKey(const ValueKey('codec-note')), findsNothing);
    });
  });

  group('remembering for the device', () {
    testWidgets('a pick is saved under the device, with the answer it got', (tester) async {
      final memory = CodecMemory.instance = CodecMemory();
      await _pump(tester, _Session());
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(memory.of('office-pc'), VideoCodec.h264);
      expect(memory.of('another-pc'), isNull);
    });

    testWidgets('a pick the other computer takes from the next connection is saved too', (
      tester,
    ) async {
      final memory = CodecMemory.instance = CodecMemory();
      await _pump(tester, _Session(options: const MockOptions.test(videoCodecSwitch: false)));
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.hevc);
      expect(memory.of('office-pc'), VideoCodec.hevc);
    });

    testWidgets('auto deletes the record', (tester) async {
      final memory = CodecMemory.instance = CodecMemory(
        initial: const {'office-pc': VideoCodec.h264},
      );
      await _pump(tester, _Session(preferred: VideoCodec.h264));
      await _openCodecs(tester);
      expect(_ticked(VideoCodec.h264), findsOneWidget);
      expect(_status(tester), 'Using H.264');
      await _pick(tester, VideoCodec.auto);
      expect(memory.of('office-pc'), isNull);
    });

    testWidgets('a saved codec this connection cannot do is dropped by picking auto', (
      tester,
    ) async {
      final memory = CodecMemory.instance = CodecMemory(
        initial: const {'office-pc': VideoCodec.hevc},
      );
      final s = _Session(
        options: const MockOptions.test(platform: DevicePlatform.android),
        preferred: VideoCodec.hevc,
      );
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.auto);
      expect(s.asked, [VideoCodec.auto]);
      expect(memory.of('office-pc'), isNull);
    });

    testWidgets('works where nothing is kept between sessions', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(s.preferredVideoCodec, VideoCodec.h264);
    });
  });

  group('a recording', () {
    Future<void> record(_Session s) async {
      await s.startRecording('/tmp/clips/session.webm');
    }

    testWidgets('goes on in a new segment when the codec changes, and the toast says so', (
      tester,
    ) async {
      final s = _Session();
      await _pump(tester, s);
      await record(s);
      await _settle(tester);
      expect(s.assistanceState.recordingPath, '/tmp/clips/session.webm');
      expect(find.text('Recording has started a new segment'), findsNothing);

      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(s.assistanceState.recordingPath, '/tmp/clips/session-2.mp4');
      expect(find.text('Recording has started a new segment'), findsOneWidget);
    });

    testWidgets('starting and stopping a recording is no new segment', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await record(s);
      await _settle(tester);
      await s.stopRecording();
      await _settle(tester);
      expect(find.text('Recording has started a new segment'), findsNothing);
    });

    testWidgets('a codec change without a recording says nothing about one', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.h264);
      expect(find.text('Recording has started a new segment'), findsNothing);
    });

    testWidgets('a pick during a recording is not refused', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await record(s);
      await _settle(tester);
      await _openCodecs(tester);
      await _pick(tester, VideoCodec.hevc);
      expect(s.asked, [VideoCodec.hevc]);
      expect(_status(tester), 'Using HEVC (H.265)');
      expect(find.text('Could not change the codec'), findsNothing);
    });
  });
}
