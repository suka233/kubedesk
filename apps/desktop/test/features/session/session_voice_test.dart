import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/util/open_microphone_settings.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '../voice/_voice_fakes.dart';
import '_harness.dart';

const _sessionId = 'fake-1';

class _Env {
  _Env(this.client, this.voice, this.session);

  final FakeVoiceClient client;
  final FakeVoiceSession voice;
  final FakeRemoteSession session;
}

final _micButton = find.byKey(const ValueKey('voice-toolbar-start'));
final _callingSegment = find.byKey(const ValueKey('voice-toolbar-calling'));
final _callSegment = find.byKey(const ValueKey('voice-toolbar-call'));
final _badge = find.byKey(const ValueKey('session-voice-badge'));

Future<_Env> _pump(
  WidgetTester tester, {
  FakeVoiceSession? voice,
  bool withVoice = true,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  FakeControlSwitch? controlSwitch,
}) async {
  final client = FakeVoiceClient();
  final session = FakeRemoteSession();
  final call = client.sessions[(false, _sessionId)] = voice ?? FakeVoiceSession();
  // The toolbar stays where the test taps it, however long the test waits.
  SessionViewState.of(session).toolbarPinned = true;
  await pumpSession(
    tester,
    SessionPage(
      session: session,
      voice: withVoice ? client : null,
      controlSwitch: controlSwitch,
    ),
    size: size,
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  return _Env(client, call, session);
}

/// Delivers what the call reported, then draws it.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Moves the shared clock by hand and lets a tick reach the widgets.
class _Clock {
  _Clock() {
    SecondClock.source = () => _start.add(offset);
    addTearDown(() => SecondClock.source = DateTime.now);
  }

  final _start = DateTime(2026, 11, 20, 10);
  Duration offset = Duration.zero;

  Future<void> advance(WidgetTester tester, Duration by) async {
    offset += by;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  group('the voice button of the toolbar', () {
    testWidgets('is not there without a voice interface', (tester) async {
      await _pump(tester, withVoice: false);
      expect(_micButton, findsNothing);
      expect(find.byIcon(Icons.mic_outlined), findsNothing);
    });

    testWidgets('is not there while the other side does not support voice', (tester) async {
      await _pump(tester, voice: FakeVoiceSession(null));
      expect(_micButton, findsNothing);
    });

    testWidgets('is there when voice works, with a microphone icon', (tester) async {
      await _pump(tester);
      expect(_micButton, findsOneWidget);
      expect(find.descendant(of: _micButton, matching: find.byIcon(Icons.mic_outlined)), findsOne);
    });

    testWidgets('appears once the capability becomes known', (tester) async {
      final env = await _pump(tester, voice: FakeVoiceSession(null));
      expect(_micButton, findsNothing);
      env.voice.emit(const VoiceCallState());
      await _settle(tester);
      expect(_micButton, findsOneWidget);
    });

    testWidgets('says what it is and that it is not the remote audio', (tester) async {
      await _pump(tester);
      final tip = tester.widget<Tooltip>(
        find.descendant(of: _micButton, matching: find.byType(Tooltip)),
      );
      expect(tip.message, contains('Voice call'));
      expect(tip.message, contains('Separate from Remote audio'));
    });
  });

  group('the voice button and the permission of the session', () {
    Future<MockRemoteSession> pumpMock(WidgetTester tester) async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final session = await client.connect(const ConnectRequest(peerId: 'office-pc'));
      await pumpSession(
        tester,
        SessionPage(session: session, voice: client),
        controls: FakeWindowControls(),
      );
      await tester.pump();
      return session as MockRemoteSession;
    }

    testWidgets('follows what the other side allows', (tester) async {
      final session = await pumpMock(tester);
      expect(_micButton, findsOneWidget);

      session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.voice),
      );
      await _settle(tester);
      expect(_micButton, findsNothing);

      session.simulatePermissions(SessionPermission.values.toSet());
      await _settle(tester);
      expect(_micButton, findsOneWidget);
    });

    testWidgets('and the remote audio is a separate button', (tester) async {
      await pumpMock(tester);
      // Two things, side by side in the toolbar: a speaker and a microphone.
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
      expect(_micButton, findsOneWidget);
      await tester.tap(find.byIcon(Icons.volume_off_rounded));
      await _settle(tester);
      expect(find.text('Remote audio'), findsOneWidget);
      // Nothing of the call in the audio popover.
      expect(find.text('Voice call'), findsNothing);
    });

    testWidgets('a call keeps its controls when the permission goes while it is on', (
      tester,
    ) async {
      final session = await pumpMock(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      expect(_callingSegment, findsOneWidget);

      session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.voice),
      );
      await _settle(tester);
      // The core ends the call; what became of it is told, nothing more is offered.
      expect(find.text('Voice calls were turned off, so the call ended.'), findsOneWidget);
      expect(_micButton, findsNothing);
      expect(_callingSegment, findsNothing);
    });
  });

  group('placing a call', () {
    testWidgets('asks the core once and says that it is calling', (tester) async {
      final env = await _pump(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      expect(env.voice.log, ['call']);
      expect(_callingSegment, findsOneWidget);
      expect(find.text('Calling Office PC…'), findsOneWidget);
      expect(
        find.text('Waiting for them to answer. You can keep working meanwhile.'),
        findsOneWidget,
      );
      // The toolbar has no start button now, and there is a way to cancel.
      expect(_micButton, findsNothing);
      expect(find.byKey(const ValueKey('voice-hang-up')), findsNWidgets(2));
    });

    testWidgets('cancelling ends it and says nothing more', (tester) async {
      final env = await _pump(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-hang-up')).first);
      await _settle(tester);
      expect(env.voice.log, ['call', 'hangUp 1']);
      expect(_micButton, findsOneWidget);
      expect(find.text('Calling Office PC…'), findsNothing);
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });

    testWidgets('the other side answers: the call shows how long it lasts', (tester) async {
      final clock = _Clock();
      final env = await _pump(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      env.voice.active();
      await _settle(tester);

      expect(_callSegment, findsOneWidget);
      expect(find.descendant(of: _callSegment, matching: find.text('00:00')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mute')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-hang-up')), findsOneWidget);
      // The calling notice is gone; the badge in the corner says it instead.
      expect(find.text('Calling Office PC…'), findsNothing);
      expect(find.descendant(of: _badge, matching: find.text('In call 00:00')), findsOneWidget);

      await clock.advance(tester, const Duration(seconds: 65));
      expect(find.descendant(of: _callSegment, matching: find.text('01:05')), findsOneWidget);
      expect(find.text('In call 01:05'), findsOneWidget);
    });

    testWidgets('mute switches the microphone off and says so', (tester) async {
      _Clock();
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      expect(find.descendant(of: _callSegment, matching: find.byIcon(Icons.mic_rounded)), findsOne);

      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await _settle(tester);
      expect(env.voice.log, ['mute 1 true']);
      expect(
        find.descendant(of: _callSegment, matching: find.byIcon(Icons.mic_off_rounded)),
        findsOne,
      );
      expect(find.text('In call 00:00, you are muted'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await _settle(tester);
      expect(env.voice.log, ['mute 1 true', 'mute 1 false']);
      expect(find.text('In call 00:00'), findsOneWidget);
    });

    testWidgets('the other side muting is told in the badge', (tester) async {
      _Clock();
      final env = await _pump(tester);
      env.voice.active(peerMuted: true);
      await _settle(tester);
      expect(find.text('In call 00:00, other side muted'), findsOneWidget);
      env.voice.active(localMuted: true, peerMuted: true);
      await _settle(tester);
      expect(find.text('In call 00:00, you are muted, other side muted'), findsOneWidget);
      env.voice.active();
      await _settle(tester);
      expect(find.text('In call 00:00'), findsOneWidget);
    });

    testWidgets('hanging up ends the call; no notice for one that this side ended', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _settle(tester);
      expect(env.voice.log, ['hangUp 1']);
      expect(_micButton, findsOneWidget);
      expect(_callSegment, findsNothing);
      expect(_badge, findsNothing);
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });

    testWidgets('a call that could not be placed is a toast, with the reason', (tester) async {
      final env = await _pump(tester);
      env.voice.callError = const KdError('permission_denied', 'no');
      await tester.tap(_micButton);
      await _settle(tester);
      expect(find.text('Voice calls are not allowed in this session.'), findsOneWidget);
      expect(_micButton, findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      env.voice.callError = const KdError('voice_busy', 'busy');
      await tester.tap(_micButton);
      await _settle(tester);
      expect(find.text('A call is already in progress.'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      env.voice.callError = const KdError('unavailable', 'no user');
      await tester.tap(_micButton);
      await _settle(tester);
      expect(find.text('The other computer cannot take calls right now.'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      env.voice.callError = StateError('anything else');
      await tester.tap(_micButton);
      await _settle(tester);
      expect(find.text('The call did not work. Try again.'), findsOneWidget);
    });
  });

  group('how a call that is not up ends', () {
    final cases = <(String, VoiceEndReason, String, IconData)>[
      (
        'declined',
        VoiceEndReason.peerRejected,
        'The other side declined the call.',
        Icons.phone_disabled_rounded,
      ),
      ('hung up', VoiceEndReason.peerHungUp, 'The other side hung up.', Icons.call_end_rounded),
      (
        'busy',
        VoiceEndReason.busy,
        'The other side is busy with another call. Try again later.',
        Icons.phone_paused_rounded,
      ),
      (
        'no microphone on the other side',
        VoiceEndReason.peerMicrophonePermissionDenied,
        'The other side has not allowed KubeDesk to use the microphone, so the call could not '
            'connect. Ask them to allow it in the system settings.',
        Icons.mic_off_rounded,
      ),
      (
        'turned off',
        VoiceEndReason.revoked,
        'Voice calls were turned off, so the call ended.',
        Icons.error_outline_rounded,
      ),
      (
        'unavailable',
        VoiceEndReason.unavailable,
        'The other computer cannot take calls right now.',
        Icons.error_outline_rounded,
      ),
      (
        'device failure',
        VoiceEndReason.mediaError,
        'The audio device failed and the call ended. Check the microphone and speakers, then try again.',
        Icons.error_outline_rounded,
      ),
    ];

    for (final (name, reason, text, icon) in cases) {
      testWidgets('$name is told, can be closed, and goes away by itself', (tester) async {
        final env = await _pump(tester);
        await tester.tap(_micButton);
        await _settle(tester);
        env.voice.ended(reason, id: 1);
        await _settle(tester);

        expect(find.text(text), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(ValueKey('session-voice-notice-end-${reason.code}')),
            matching: find.byIcon(icon),
          ),
          findsOneWidget,
        );
        // The button to place a call again is there.
        expect(_micButton, findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('voice-end-dismiss')));
        await _settle(tester);
        expect(find.text(text), findsNothing);
      });
    }

    testWidgets('a call nobody answered says so, and goes after a few seconds', (tester) async {
      final env = await _pump(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      env.voice.ended(VoiceEndReason.timeout);
      await _settle(tester);
      expect(find.text('The other side did not answer.'), findsOneWidget);

      await tester.pump(const Duration(seconds: 9));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('The other side did not answer.'), findsNothing);
    });

    testWidgets('a session that ends takes the call with it, quietly', (tester) async {
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      env.voice.ended(VoiceEndReason.disconnected);
      await _settle(tester);
      expect(_badge, findsNothing);
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });
  });

  group('a call from the other side', () {
    testWidgets('rings under the toolbar with Answer and Decline and a countdown', (tester) async {
      final clock = _Clock();
      final env = await _pump(tester);
      env.voice.ring();
      await _settle(tester);

      expect(find.text('Office PC is calling you'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-answer')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-decline')), findsOneWidget);
      expect(find.text('Stops ringing in 30 s'), findsOneWidget);
      // The toolbar button is not a way to answer.
      expect(find.byKey(const ValueKey('voice-toolbar-ringing')), findsOneWidget);
      expect(
        tester.widget<KdIconButton>(find.byKey(const ValueKey('voice-toolbar-ringing'))).onPressed,
        isNull,
      );

      await clock.advance(tester, const Duration(seconds: 12));
      expect(find.text('Stops ringing in 18 s'), findsOneWidget);
    });

    testWidgets('Answer answers the call', (tester) async {
      final env = await _pump(tester);
      env.voice.ring(7);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _settle(tester);
      expect(env.voice.log, ['answer 7']);
      expect(find.text('Office PC is calling you'), findsNothing);
      expect(_callSegment, findsOneWidget);
      expect(_badge, findsOneWidget);
    });

    testWidgets('Decline declines it and tells nothing more', (tester) async {
      final env = await _pump(tester);
      env.voice.ring(7);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-decline')));
      await _settle(tester);
      expect(env.voice.log, ['reject 7']);
      expect(find.text('Office PC is calling you'), findsNothing);
      expect(_micButton, findsOneWidget);
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });

    testWidgets('a call that rang out is a missed call', (tester) async {
      final env = await _pump(tester);
      env.voice.ring();
      await _settle(tester);
      env.voice.ended(VoiceEndReason.timeout);
      await _settle(tester);
      expect(find.text('Office PC is calling you'), findsNothing);
      expect(find.text('Missed call.'), findsOneWidget);
    });

    testWidgets('a caller who hangs up first takes the ringing away', (tester) async {
      final env = await _pump(tester);
      env.voice.ring();
      await _settle(tester);
      env.voice.ended(VoiceEndReason.peerHungUp);
      await _settle(tester);
      expect(find.byKey(const ValueKey('voice-answer')), findsNothing);
      expect(find.text('The other side hung up.'), findsOneWidget);
    });

    testWidgets('the calls of two sessions do not mix', (tester) async {
      final env = await _pump(tester);
      env.client.of('another').ring();
      await _settle(tester);
      expect(find.text('Office PC is calling you'), findsNothing);
      expect(env.voice.log, isEmpty);
    });
  });

  group('the microphone', () {
    var opened = 0;
    var openResult = true;

    setUp(() {
      opened = 0;
      openResult = true;
      final old = microphoneSettingsOpener;
      microphoneSettingsOpener = () async {
        opened++;
        return openResult;
      };
      addTearDown(() => microphoneSettingsOpener = old);
    });

    final explainTitle = find.text('Use your microphone for calls?');
    final deniedTitle = find.text('Microphone access is off');

    testWidgets('granted: the call is placed without a word', (tester) async {
      final env = await _pump(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      expect(explainTitle, findsNothing);
      expect(deniedTitle, findsNothing);
      expect(env.voice.log, ['call']);
    });

    testWidgets('the first time it says why, and only then lets the system ask', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      await tester.tap(_micButton);
      await _settle(tester);

      // A notice under the toolbar, not a dialog: the session stays in use.
      expect(explainTitle, findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.textContaining('while the call is on'), findsOneWidget);
      // Nothing was asked of the system yet, and no call was placed.
      expect(env.voice.log, isEmpty);

      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _settle(tester);
      expect(env.voice.log, ['request microphone', 'call']);
      expect(explainTitle, findsNothing);
      expect(_callingSegment, findsOneWidget);
    });

    testWidgets('"Not now" leaves everything as it was', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      await tester.tap(_micButton);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _settle(tester);
      expect(explainTitle, findsNothing);
      expect(env.voice.log, isEmpty);
      expect(_micButton, findsOneWidget);
    });

    testWidgets('pressing again while the question is up asks nothing more', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      await tester.tap(_micButton);
      await _settle(tester);
      await tester.tap(_micButton);
      await _settle(tester);
      expect(explainTitle, findsOneWidget);
      expect(env.voice.log, isEmpty);
    });

    testWidgets('refused at the system prompt leads to the settings', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      env.voice.afterRequest = MicrophonePermission.denied;
      await tester.tap(_micButton);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _settle(tester);
      expect(env.voice.log, ['request microphone']);
      expect(explainTitle, findsNothing);
      expect(deniedTitle, findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mic-open-settings')), findsOneWidget);
    });

    testWidgets('already refused: no second explanation, the way to the settings', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      await tester.tap(_micButton);
      await _settle(tester);

      expect(explainTitle, findsNothing);
      expect(deniedTitle, findsOneWidget);
      expect(env.voice.log, isEmpty);

      await tester.tap(find.byKey(const ValueKey('voice-mic-open-settings')));
      await _settle(tester);
      expect(opened, 1);
      expect(env.voice.log, isEmpty);

      // Closing it puts the question away.
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _settle(tester);
      expect(deniedTitle, findsNothing);
    });

    testWidgets('the way to the settings names the page for this system', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      await tester.tap(_micButton);
      await _settle(tester);
      expect(
        find.textContaining('KubeDesk is not allowed to use the microphone.'),
        findsOneWidget,
      );
    });

    testWidgets('settings that cannot be opened are said, so the person looks themselves', (
      tester,
    ) async {
      final env = await _pump(tester);
      openResult = false;
      env.voice.permission = MicrophonePermission.denied;
      await tester.tap(_micButton);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mic-open-settings')));
      await _settle(tester);
      expect(opened, 1);
      expect(find.textContaining('Could not open the system settings'), findsOneWidget);
    });

    testWidgets('the core refusing the microphone leads to the settings as well', (tester) async {
      final env = await _pump(tester);
      // The status could not be told (unknown), so the call went out and failed.
      env.voice.permission = MicrophonePermission.unknown;
      env.voice.callError = const KdError('microphone_permission_denied', 'no');
      await tester.tap(_micButton);
      await _settle(tester);
      expect(deniedTitle, findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(_micButton, findsOneWidget);
    });

    testWidgets('a call that ends because of the microphone offers the settings in the notice', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.voice.active();
      await _settle(tester);
      env.voice.ended(VoiceEndReason.microphonePermissionDenied);
      await _settle(tester);
      expect(
        find.text('KubeDesk is not allowed to use the microphone, so the call could not start.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('voice-end-open-settings')));
      await _settle(tester);
      expect(opened, 1);
    });

    testWidgets('answering sorts it out too, and the call keeps ringing meanwhile', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.notDetermined;
      env.voice.ring();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _settle(tester);
      expect(explainTitle, findsOneWidget);
      expect(env.voice.log, isEmpty);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _settle(tester);
      expect(env.voice.log, ['request microphone', 'answer 1']);
      expect(_callSegment, findsOneWidget);
    });

    testWidgets(
      'a refused microphone keeps the call ringing, and Not now brings the buttons back',
      (
        tester,
      ) async {
        final env = await _pump(tester);
        env.voice.permission = MicrophonePermission.denied;
        env.voice.ring();
        await _settle(tester);
        await tester.tap(find.byKey(const ValueKey('voice-answer')));
        await _settle(tester);
        expect(deniedTitle, findsOneWidget);
        expect(find.byKey(const ValueKey('voice-answer')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
        await _settle(tester);
        expect(env.voice.log, isEmpty);
        expect(find.text('Office PC is calling you'), findsOneWidget);
        expect(find.byKey(const ValueKey('voice-answer')), findsOneWidget);
      },
    );

    testWidgets('a caller who gives up takes the question away with the ringing', (tester) async {
      final env = await _pump(tester);
      env.voice.permission = MicrophonePermission.denied;
      env.voice.ring();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _settle(tester);
      env.voice.ended(VoiceEndReason.peerHungUp);
      await _settle(tester);
      expect(deniedTitle, findsNothing);
      expect(find.text('The other side hung up.'), findsOneWidget);
    });
  });

  group('layout and language', () {
    final states = <String, void Function(FakeVoiceSession)>{
      'ringing': (v) => v.ring(),
      'calling': (v) => v.emit(const VoiceCallState(id: 1, phase: VoicePhase.outgoing)),
      'connecting': (v) => v.emit(const VoiceCallState(id: 1, phase: VoicePhase.connecting)),
      'in call, both muted': (v) => v.active(localMuted: true, peerMuted: true),
      'the other side has no microphone': (v) =>
          v.ended(VoiceEndReason.peerMicrophonePermissionDenied),
      'this side has no microphone': (v) => v.ended(VoiceEndReason.microphonePermissionDenied),
    };

    for (final (size, label) in [
      (const Size(480, 520), '480 wide'),
      (const Size(320, 568), '320 by 568'),
    ]) {
      for (final brightness in Brightness.values) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          testWidgets('every state fits $label (${brightness.name}, ${locale.languageCode})', (
            tester,
          ) async {
            final env = await _pump(tester, size: size, brightness: brightness, locale: locale);
            for (final entry in states.entries) {
              entry.value(env.voice);
              await _settle(tester);
              expect(tester.takeException(), isNull, reason: entry.key);
            }
            // The question about the microphone, both ways.
            env.voice.permission = MicrophonePermission.notDetermined;
            await tester.tap(_micButton);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: 'explain');
            await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
            await _settle(tester);
            env.voice.permission = MicrophonePermission.denied;
            await tester.tap(_micButton);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: 'denied');
          });
        }
      }
    }

    testWidgets('the words come in Chinese too', (tester) async {
      _Clock();
      final env = await _pump(tester, locale: const Locale('zh'));
      env.voice.ring();
      await _settle(tester);
      expect(find.text('Office PC 来电'), findsOneWidget);
      expect(find.text('接听'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('30 秒后停止响铃'), findsOneWidget);

      env.voice.active(peerMuted: true);
      await _settle(tester);
      expect(find.text('通话中 00:00，对方已静音'), findsOneWidget);

      env.voice.ended(VoiceEndReason.peerHungUp);
      await _settle(tester);
      expect(find.text('对方已挂断。'), findsOneWidget);
    });
  });
}
