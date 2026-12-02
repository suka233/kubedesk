import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_voice.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';
import '../../support/voice_fakes.dart';

const _entry = 'Voice call';
final _row = find.byKey(const ValueKey('session-voice-entry'));

class _Env {
  _Env(this.session, this.voice);

  final MockRemoteSession session;
  final FakeVoiceSession voice;
}

Future<_Env> _pump(
  WidgetTester tester, {
  FakeVoiceSession? voice,
  Size size = kPhone,
  AppSettings? settings,
}) async {
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 'voice-1',
    peerId: 'office-pc',
    peerName: 'Office PC',
    peerPlatform: DevicePlatform.windows,
  );
  addTearDown(session.close);
  final client = FakeVoiceClient();
  final call = client.sessions[(false, 'voice-1')] = voice ?? FakeVoiceSession();
  await pumpMobileApp(
    tester,
    SessionPage(session: session, voice: client),
    size: size,
    prefs: MobilePrefs(),
    settings: settings ?? const AppSettings(serverAddress: kTestServer),
    settle: false,
  );
  await tester.pump(const Duration(milliseconds: 500));
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  return _Env(session, call);
}

/// Lets an animation finish while a spinner (which never ends) may be on screen.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Opens the options sheet and scrolls down to the tools, where the call is
/// ([to] is the row to bring into view; the one under the call's by default).
Future<void> _openMore(WidgetTester tester, {Finder? to}) async {
  await tester.tap(find.byIcon(Icons.more_horiz_rounded));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.dragUntilVisible(
    to ?? find.byIcon(Icons.keyboard_command_key_rounded).last,
    find.byType(ListView).first,
    const Offset(0, -80),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _start(WidgetTester tester) async {
  await _openMore(tester, to: _row);
  await tester.tap(_row);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUp(resetSessionCoach);

  group('the row of the options sheet', () {
    testWidgets('is not there while the other side does not support voice', (tester) async {
      await _pump(tester, voice: FakeVoiceSession(null));
      await _openMore(tester);
      expect(_row, findsNothing);
    });

    testWidgets('is there when voice works, and says it is not the remote audio', (tester) async {
      await _pump(tester);
      await _openMore(tester, to: _row);
      expect(_row, findsOneWidget);
      expect(find.text(_entry), findsOneWidget);
      expect(
        find.text('Talk with the other side through your microphone. Separate from Remote audio.'),
        findsOneWidget,
      );
    });

    testWidgets('follows what the other side allows', (tester) async {
      final env = await _pump(tester);
      env.session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.voice),
      );
      await tester.pump();
      await _openMore(tester);
      expect(_row, findsNothing);
    });

    testWidgets('places a call when tapped, and the sheet closes', (tester) async {
      final env = await _pump(tester);
      await _start(tester);
      expect(env.voice.log, ['call']);
      expect(find.text('Options'), findsNothing);
      expect(find.text('Calling Office PC…'), findsOneWidget);
    });

    testWidgets('is greyed out while a call is on', (tester) async {
      final env = await _pump(tester);
      env.voice.active();
      await tester.pump();
      await _openMore(tester, to: _row);
      expect(tester.widget<KdNavRow>(_row).onTap, isNull);
      expect(find.text('A call is already going'), findsOneWidget);
    });
  });

  group('the call at the top of the picture', () {
    testWidgets('calling can be cancelled', (tester) async {
      final env = await _pump(tester);
      await _start(tester);
      expect(find.byKey(const ValueKey('voice-hang-up')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _settle(tester);
      expect(env.voice.log, ['call', 'hangUp 1']);
      expect(find.text('Calling Office PC…'), findsNothing);
    });

    testWidgets('in a call: who, how long, mute and hang up', (tester) async {
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      expect(find.text('In a call with Office PC'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-elapsed')), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await _settle(tester);
      expect(env.voice.log, ['mute 1 true']);
      expect(find.text('You are muted'), findsOneWidget);
      expect(find.byIcon(Icons.mic_off_rounded), findsOneWidget);

      env.voice.active(peerMuted: true);
      await _settle(tester);
      expect(find.text('The other side is muted'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _settle(tester);
      expect(env.voice.log, ['mute 1 true', 'hangUp 1']);
      expect(find.text('In a call with Office PC'), findsNothing);
    });

    testWidgets('the time moves on', (tester) async {
      var now = DateTime(2026, 11, 20, 10);
      VoiceLive.clock = () => now;
      addTearDown(() => VoiceLive.clock = DateTime.now);
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      expect(find.text('00:00'), findsOneWidget);
      now = now.add(const Duration(minutes: 1, seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('01:05'), findsOneWidget);
    });

    testWidgets('a call from the other side rings with Answer and Decline', (tester) async {
      var now = DateTime(2026, 11, 20, 10);
      VoiceLive.clock = () => now;
      addTearDown(() => VoiceLive.clock = DateTime.now);
      final env = await _pump(tester);
      env.voice.ring(4);
      await _settle(tester);
      expect(find.text('Office PC is calling you'), findsOneWidget);
      expect(find.text('Stops ringing in 30 s'), findsOneWidget);
      now = now.add(const Duration(seconds: 12));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Stops ringing in 18 s'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _settle(tester);
      expect(env.voice.log, ['answer 4']);
      expect(find.text('In a call with Office PC'), findsOneWidget);
    });

    testWidgets('Decline declines it', (tester) async {
      final env = await _pump(tester);
      env.voice.ring(4);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-decline')));
      await _settle(tester);
      expect(env.voice.log, ['reject 4']);
      expect(find.text('Office PC is calling you'), findsNothing);
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });

    final cases = <(String, VoiceEndReason, String)>[
      ('declined', VoiceEndReason.peerRejected, 'The other side declined the call.'),
      ('hung up', VoiceEndReason.peerHungUp, 'The other side hung up.'),
      (
        'busy',
        VoiceEndReason.busy,
        'The other side is busy with another call. Try again later.',
      ),
      (
        'no microphone on the other side',
        VoiceEndReason.peerMicrophonePermissionDenied,
        'The other side has not allowed KubeDesk to use the microphone, so the call could not '
            'connect. Ask them to allow it in the system settings.',
      ),
      ('turned off', VoiceEndReason.revoked, 'Voice calls were turned off, so the call ended.'),
      (
        'device failure',
        VoiceEndReason.mediaError,
        'The audio device failed and the call ended. Check the microphone and speakers, then try again.',
      ),
    ];
    for (final (name, reason, text) in cases) {
      testWidgets('$name is told, and can be closed', (tester) async {
        final env = await _pump(tester);
        await _start(tester);
        env.voice.ended(reason);
        await _settle(tester);
        expect(find.text(text), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('voice-end-dismiss')));
        await _settle(tester);
        expect(find.text(text), findsNothing);
      });
    }

    testWidgets('a call nobody answered goes away by itself', (tester) async {
      final env = await _pump(tester);
      await _start(tester);
      env.voice.ended(VoiceEndReason.timeout);
      await _settle(tester);
      expect(find.text('The other side did not answer.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 9));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('The other side did not answer.'), findsNothing);
    });

    testWidgets('a missed call says so', (tester) async {
      final env = await _pump(tester);
      env.voice.ring();
      await _settle(tester);
      env.voice.ended(VoiceEndReason.timeout);
      await _settle(tester);
      expect(find.text('Missed call.'), findsOneWidget);
    });

    testWidgets('a call that could not be placed is told with the reason', (tester) async {
      final env = await _pump(tester);
      env.voice.callError = const KdError('permission_denied', 'no');
      await _start(tester);
      expect(find.text('Voice calls are not allowed in this session.'), findsOneWidget);
    });
  });

  group('the microphone', () {
    var opened = 0;
    setUp(() {
      opened = 0;
      final old = microphoneSettingsOpener;
      microphoneSettingsOpener = () async {
        opened++;
        return true;
      };
      addTearDown(() => microphoneSettingsOpener = old);
    });

    /// A test that runs as [platform] and puts the real one back before it ends.
    void micTest(
      String name,
      Future<void> Function(WidgetTester tester) body, {
      TargetPlatform platform = TargetPlatform.android,
    }) => testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    final explain = find.text('Use your microphone for calls?');
    final denied = find.text('Microphone access is off');

    micTest('the first time it says why, then asks the system, then calls', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      await _start(tester);
      expect(explain, findsOneWidget);
      expect(env.voice.log, isEmpty);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _settle(tester);
      expect(env.voice.log, ['request microphone', 'call']);
      expect(explain, findsNothing);
    });

    micTest('"Not now" leaves everything as it was', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      await _start(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _settle(tester);
      expect(explain, findsNothing);
      expect(env.voice.log, isEmpty);
    });

    micTest('refused leads to the settings', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      await _start(tester);
      expect(denied, findsOneWidget);
      expect(env.voice.log, isEmpty);
      await tester.tap(find.byKey(const ValueKey('voice-mic-open-settings')));
      await _settle(tester);
      expect(opened, 1);
    });

    micTest('on iOS there is no settings button, the words say where to go', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      await _start(tester);
      expect(find.textContaining('Open Settings, find KubeDesk'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mic-open-settings')), findsNothing);
    }, platform: TargetPlatform.iOS);

    micTest('answering sorts it out first, and the call keeps ringing', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      env.voice.ring();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _settle(tester);
      expect(denied, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _settle(tester);
      expect(find.text('Office PC is calling you'), findsOneWidget);
      expect(env.voice.log, isEmpty);
    });
  });

  group('layout and language', () {
    final states = <String, void Function(FakeVoiceSession)>{
      'ringing': (v) => v.ring(),
      'calling': (v) => v.emit(const VoiceCallState(id: 1, phase: VoicePhase.outgoing)),
      'in call, both muted': (v) => v.active(localMuted: true, peerMuted: true),
      'the other side has no microphone': (v) =>
          v.ended(VoiceEndReason.peerMicrophonePermissionDenied),
      'this side has no microphone': (v) => v.ended(VoiceEndReason.microphonePermissionDenied),
    };

    for (final (size, label) in [(kSmallPhone, '320 wide'), (kPhoneLandscape, 'landscape')]) {
      for (final lang in [LanguageSetting.en, LanguageSetting.zh]) {
        testWidgets('every state fits $label (${lang.name})', (tester) async {
          final env = await _pump(
            tester,
            size: size,
            settings: AppSettings(serverAddress: kTestServer, language: lang),
          );
          for (final entry in states.entries) {
            entry.value(env.voice);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: entry.key);
          }
          env.voice.permission = MicrophonePermission.notDetermined;
          env.voice.ended(VoiceEndReason.peerHungUp);
          await _settle(tester);
          await _start(tester);
          expect(tester.takeException(), isNull, reason: 'explain');
        });
      }
    }

    testWidgets('the words come in Chinese too', (tester) async {
      final env = await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      env.voice.ring();
      await _settle(tester);
      expect(find.text('Office PC 来电'), findsOneWidget);
      expect(find.text('接听'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      env.voice.active(peerMuted: true);
      await _settle(tester);
      expect(find.text('对方已静音'), findsOneWidget);
      env.voice.ended(VoiceEndReason.peerHungUp);
      await _settle(tester);
      expect(find.text('对方已挂断。'), findsOneWidget);
    });
  });
}
