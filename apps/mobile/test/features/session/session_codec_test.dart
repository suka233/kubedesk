import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_codec.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

/// A mock session that writes down the codecs it was asked for, and can offer
/// other codecs than the mock does, or refuse the request.
class _Session extends MockRemoteSession {
  _Session({
    super.options = const MockOptions.test(platform: DevicePlatform.android),
    VideoCodec preferred = VideoCodec.auto,
    this._offered,
    this.fail = false,
  }) : super(
         sessionId: 'codec-1',
         peerId: 'office-pc',
         peerName: 'Office PC',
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

  static const _h264 = SessionStats(fps: 30, bitrateKbps: 4200, rttMs: 18, codec: 'H264');

  @override
  SessionStats get currentStats => _h264;

  @override
  Stream<SessionStats> get stats => _stats.stream;
}

/// A session that has no codec interface at all.
class _Bare implements RemoteSession {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Future<MobilePrefs> _pump(
  WidgetTester tester,
  RemoteSession session, {
  LanguageSetting language = LanguageSetting.en,
  MobilePrefs? prefs,
}) async {
  resetSessionCoach();
  prefs ??= MobilePrefs();
  addTearDown(session.close);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: prefs,
    settings: AppSettings(serverAddress: kTestServer, language: language),
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  return prefs;
}

final _row = find.byKey(const ValueKey('session-codec'));

/// Opens the options sheet, which has the codec row among the picture settings.
Future<void> _openOptions(WidgetTester tester, {bool zh = false}) async {
  await tester.tap(find.byTooltip(zh ? '更多' : 'More'));
  await tester.pumpAndSettle();
}

/// Opens the choice of codecs from the options sheet (which it opens first,
/// unless it is open already).
Future<void> _openChoices(WidgetTester tester, {bool zh = false}) async {
  if (_row.evaluate().isEmpty) await _openOptions(tester, zh: zh);
  await tester.tap(_row);
  await tester.pumpAndSettle();
}

String _status(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: _row, matching: find.byType(Text)))
    .map((t) => t.data!)
    .last;

Finder _choice(String label) =>
    find.descendant(of: find.byType(BottomSheet).last, matching: find.text(label));

Future<void> _pick(WidgetTester tester, String label) async {
  await tester.tap(_choice(label));
  await tester.pumpAndSettle();
}

void main() {
  setUp(resetSessionCoach);

  group('the row', () {
    testWidgets('says which codec the picture uses', (tester) async {
      await _pump(tester, _Session());
      await _openOptions(tester);
      expect(find.descendant(of: _row, matching: find.text('Codec')), findsOneWidget);
      expect(_status(tester), 'Using H.264');
    });

    testWidgets('is in Chinese too', (tester) async {
      await _pump(tester, _Session(), language: LanguageSetting.zh);
      await _openOptions(tester, zh: true);
      expect(find.descendant(of: _row, matching: find.text('编码')), findsOneWidget);
      expect(_status(tester), '当前 H.264');
    });

    testWidgets('is not there for a session that has no codecs to choose from', (tester) async {
      expect(offersVideoCodecs(_Bare()), isFalse);
      expect(offersVideoCodecs(_Session()), isTrue);
    });
  });

  group('the choices', () {
    testWidgets('are auto and what both sides support, in a fixed order, and nothing else', (
      tester,
    ) async {
      await _pump(tester, _Session());
      await _openChoices(tester);
      expect(_choice('Auto'), findsOneWidget);
      expect(_choice('VP9'), findsOneWidget);
      expect(_choice('H.264'), findsOneWidget);
      expect(_choice('HEVC (H.265)'), findsNothing);
      expect(_choice('AV1'), findsNothing);
      final top = [
        for (final c in ['Auto', 'VP9', 'H.264']) tester.getTopLeft(_choice(c)).dy,
      ];
      expect(top, [...top]..sort());
    });

    testWidgets('are ticked at auto, with the codec in use tagged', (tester) async {
      await _pump(tester, _Session());
      await _openChoices(tester);
      Finder tick(String label) => find.descendant(
        of: find.ancestor(of: _choice(label), matching: find.byType(InkWell)).first,
        matching: find.byIcon(Icons.check_rounded),
      );
      expect(tick('Auto'), findsOneWidget);
      expect(tick('VP9'), findsNothing);
      expect(find.text('In use'), findsOneWidget);
      // H.264 is what the mock starts a phone on.
      expect(
        find.descendant(
          of: find.ancestor(of: _choice('H.264'), matching: find.byType(InkWell)).first,
          matching: find.text('In use'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('name HEVC the way the user reads it, in Chinese with its own brackets', (
      tester,
    ) async {
      await _pump(
        tester,
        _Session(
          options: const MockOptions.test(platform: DevicePlatform.windows),
        ),
        language: LanguageSetting.zh,
      );
      await _openChoices(tester, zh: true);
      expect(_choice('自动'), findsOneWidget);
      expect(_choice('HEVC（H.265）'), findsOneWidget);
    });

    testWidgets('tick auto where the saved codec is one this connection cannot do', (
      tester,
    ) async {
      final s = _Session(preferred: VideoCodec.hevc);
      await _pump(tester, s);
      await _openChoices(tester);
      expect(_choice('HEVC (H.265)'), findsNothing);
      expect(
        find.descendant(
          of: find.ancestor(of: _choice('Auto'), matching: find.byType(InkWell)).first,
          matching: find.byIcon(Icons.check_rounded),
        ),
        findsOneWidget,
      );
    });
  });

  group('picking a codec', () {
    testWidgets('asks the session and the row follows the codec in use', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(s.asked, [VideoCodec.vp9]);
      expect(s.preferredVideoCodec, VideoCodec.vp9);
      // The options sheet is still there, and nothing is announced.
      expect(_row, findsOneWidget);
      expect(_status(tester), 'Using VP9');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('says that it has not taken over while the codec in use is still the old one', (
      tester,
    ) async {
      await _pump(tester, _StuckSession());
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(_status(tester), 'VP9 selected, still on H.264');
    });

    testWidgets('does not ask again for what is chosen already', (tester) async {
      final s = _Session();
      await _pump(tester, s);
      await _openChoices(tester);
      await _pick(tester, 'Auto');
      expect(s.asked, isEmpty);
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(s.asked, [VideoCodec.vp9]);
    });

    testWidgets('goes back to auto, which restores the codec the session started with', (
      tester,
    ) async {
      final s = _Session();
      await _pump(tester, s);
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      await _openChoices(tester);
      await _pick(tester, 'Auto');
      expect(s.asked, [VideoCodec.vp9, VideoCodec.auto]);
      expect(_status(tester), 'Using H.264');
    });
  });

  group('the answer', () {
    testWidgets('"next connection" is explained before the pick and in a toast after it', (
      tester,
    ) async {
      final s = _Session(
        options: const MockOptions.test(platform: DevicePlatform.android, videoCodecSwitch: false),
      );
      await _pump(tester, s);
      await _openChoices(tester);
      expect(
        find.text(
          'The other computer runs an older version. A choice applies on the next connection.',
        ),
        findsOneWidget,
      );
      await _pick(tester, 'VP9');
      // The options sheet closes, so that the toast is not hidden behind it.
      expect(_row, findsNothing);
      expect(
        find.text('The other computer is an older version. This applies on the next connection.'),
        findsOneWidget,
      );
      expect(s.currentStats.codec, 'H264');
    });

    testWidgets('"next connection" in Chinese', (tester) async {
      final s = _Session(
        options: const MockOptions.test(platform: DevicePlatform.android, videoCodecSwitch: false),
      );
      await _pump(tester, s, language: LanguageSetting.zh);
      await _openChoices(tester, zh: true);
      await _pick(tester, 'VP9');
      expect(find.text('对方版本较旧，下次连接时生效'), findsOneWidget);
    });

    testWidgets('the row says it applies next time', (tester) async {
      final s = _Session(
        options: const MockOptions.test(platform: DevicePlatform.android, videoCodecSwitch: false),
      );
      await _pump(tester, s);
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      // Let the toast go, so that it does not cover the button.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await _openOptions(tester);
      expect(_status(tester), 'VP9 selected for the next connection');
    });

    testWidgets('a request that failed is a toast, and nothing is remembered', (tester) async {
      final prefs = await _pump(tester, _Session(fail: true));
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(find.text('Could not change the codec'), findsOneWidget);
      expect(prefs.videoCodecFor('office-pc'), isNull);
    });
  });

  group('a single codec to pick from', () {
    testWidgets('is listed all the same, with the reason that there is no other', (tester) async {
      await _pump(tester, _Session(offered: const [VideoCodec.vp9]));
      await _openChoices(tester);
      expect(_choice('Auto'), findsOneWidget);
      expect(_choice('VP9'), findsOneWidget);
      expect(
        find.text('The other computer supports only this codec, so there is nothing else to pick.'),
        findsOneWidget,
      );
    });

    testWidgets('and not even that one: only auto, with the same reason', (tester) async {
      await _pump(tester, _Session(offered: const []));
      await _openChoices(tester);
      expect(_choice('Auto'), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-footnote')), findsOneWidget);
    });

    testWidgets('has no such note where there is a choice', (tester) async {
      await _pump(tester, _Session());
      await _openChoices(tester);
      expect(find.byKey(const ValueKey('pick-footnote')), findsNothing);
    });
  });

  group('remembering for the device', () {
    testWidgets('a pick is saved under the device', (tester) async {
      final prefs = await _pump(tester, _Session());
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(prefs.videoCodecFor('office-pc'), VideoCodec.vp9);
      expect(prefs.videoCodecFor('another-pc'), isNull);
    });

    testWidgets('a pick the other computer takes from the next connection is saved too', (
      tester,
    ) async {
      final prefs = await _pump(
        tester,
        _Session(
          options: const MockOptions.test(
            platform: DevicePlatform.android,
            videoCodecSwitch: false,
          ),
        ),
      );
      await _openChoices(tester);
      await _pick(tester, 'VP9');
      expect(prefs.videoCodecFor('office-pc'), VideoCodec.vp9);
    });

    testWidgets('auto deletes the record', (tester) async {
      final prefs = MobilePrefs();
      await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
      await _pump(tester, _Session(preferred: VideoCodec.vp9), prefs: prefs);
      await _openOptions(tester);
      expect(_status(tester), 'Using VP9');
      await tester.tap(_row);
      await tester.pumpAndSettle();
      await _pick(tester, 'Auto');
      expect(prefs.videoCodecFor('office-pc'), isNull);
    });

    testWidgets('a saved codec this connection cannot do is dropped by picking auto', (
      tester,
    ) async {
      final prefs = MobilePrefs();
      await prefs.setVideoCodec('office-pc', VideoCodec.hevc);
      final s = _Session(preferred: VideoCodec.hevc);
      await _pump(tester, s, prefs: prefs);
      await _openChoices(tester);
      await _pick(tester, 'Auto');
      expect(s.asked, [VideoCodec.auto]);
      expect(prefs.videoCodecFor('office-pc'), isNull);
    });
  });
}
