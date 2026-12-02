import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/voice/voice_live.dart';

import '../collaboration/_collab_harness.dart';
import '../voice/_voice_fakes.dart';
import '_group_harness.dart';

final _notice = find.byKey(const ValueKey('session-voice-notice-muted'));
final _unmute = find.byKey(const ValueKey('voice-muted-unmute'));
final _join = find.byKey(const ValueKey('voice-toolbar-join'));
final _toolbarMute = find.byKey(const ValueKey('voice-mute'));

/// A page in which this viewer is in the call with Mia.
Future<GroupScene> _inCall(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  final s = await pumpGroup(tester, locale: locale, brightness: brightness);
  s.room.simulateVoiceJoin(s.ids[0]);
  await settleGroup(tester);
  await tester.tap(_join);
  await settleGroup(tester);
  return s;
}

void main() {
  group('being muted by the computer', () {
    testWidgets('is told, calmly, with a way to unmute', (tester) async {
      final s = await _inCall(tester);
      expect(_notice, findsNothing);

      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);
      expect(find.text('This computer muted your microphone'), findsOneWidget);
      expect(find.descendant(of: _unmute, matching: find.text('Unmute')), findsOneWidget);
      // The switch of the toolbar says it too, which stays after the line is gone.
      expect(
        find.descendant(of: _toolbarMute, matching: find.byIcon(Icons.mic_off_rounded)),
        findsOne,
      );
      // Not an alarm: neither red nor the yellow of a warning.
      const t = KdTokens.light;
      final icon = tester.widget<Icon>(
        find.descendant(of: _notice, matching: find.byIcon(Icons.mic_off_rounded)),
      );
      expect(icon.color, isNot(anyOf(t.danger, t.warning)));
    });

    testWidgets('unmutes with the button, and the line goes', (tester) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);

      await tester.tap(_unmute);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'mute 1 false']);
      expect(_notice, findsNothing);
      expect(s.state.self!.voiceMuted, isFalse);
      expect(find.descendant(of: _toolbarMute, matching: find.byIcon(Icons.mic_rounded)), findsOne);
    });

    testWidgets('is not told when this side muted itself', (tester) async {
      final s = await _inCall(tester);
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'mute 1 true']);
      expect(s.voice.state!.localMuted, isTrue);
      expect(_notice, findsNothing);
      // Nor when it takes the mute off and puts it back again.
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      expect(_notice, findsNothing);
    });

    testWidgets('goes by itself after eight seconds, and is told once for one muting', (
      tester,
    ) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);

      await tester.pump(const Duration(seconds: 7));
      expect(_notice, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_notice, findsNothing);

      // Still muted, and other things happening, do not bring it back.
      s.room.simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(_notice, findsNothing);
      expect(s.voice.state!.localMuted, isTrue);

      // A new muting is a new line.
      s.room.simulateVoiceMute(s.me, false);
      await settleGroup(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);
    });

    testWidgets('goes when this side unmutes itself', (tester) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);

      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      expect(_notice, findsNothing);
      expect(s.voice.log, ['call', 'mute 1 false']);
    });

    testWidgets('goes when the computer unmutes it, or the call is left', (tester) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      s.room.simulateVoiceMute(s.me, false);
      await settleGroup(tester);
      expect(_notice, findsNothing);

      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await settleGroup(tester);
      expect(_notice, findsNothing);
    });

    testWidgets('is not told to somebody who is not in the call', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      s.room.simulateVoiceMute(s.ids[0], true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsNothing);
    });

    testWidgets('is not there in a session of one person', (tester) async {
      final session = CollabSession();
      addTearDown(session.close);
      final client = FakeVoiceClient();
      await pumpGroupPage(tester, session, client);
      final call = client.of(session.sessionId)..active();
      await settleGroup(tester);
      call.active(localMuted: true);
      await settleGroup(tester);
      expect(_notice, findsNothing);
      expect(find.byKey(const ValueKey('voice-toolbar-call')), findsOneWidget);
    });

    testWidgets('is not told when the microphone is muted but the computer did not do it', (
      tester,
    ) async {
      final s = await _inCall(tester);
      // The roster says this side is muted, and says nothing of the computer.
      s.room.simulateVoiceMute(s.me, true);
      await settleGroup(tester);
      expect(s.state.self!.voiceMuted, isTrue);
      expect(s.state.self!.voiceMutedByHost, isFalse);
      expect(s.voice.state!.localMuted, isTrue);
      expect(_notice, findsNothing);
    });

    testWidgets('is not told when this side muted itself first and the computer then did', (
      tester,
    ) async {
      final s = await _inCall(tester);
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      // The microphone was off already: the computer's mute changes nothing.
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(s.state.self!.voiceMutedByHost, isFalse);
      expect(_notice, findsNothing);
    });

    testWidgets('is told again when the mute of the computer changes hands in the roster', (
      tester,
    ) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      expect(_notice, findsOneWidget);
      // Muted all the same, but this side took the mute over: the line has no more to say.
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      await tester.tap(_toolbarMute);
      await settleGroup(tester);
      expect(s.state.self!.voiceMuted, isTrue);
      expect(s.state.self!.voiceMutedByHost, isFalse);
      expect(_notice, findsNothing);
    });

    for (final brightness in Brightness.values) {
      testWidgets('speaks Chinese (${brightness.name})', (tester) async {
        final s = await _inCall(tester, locale: const Locale('zh'), brightness: brightness);
        s.room.simulateVoiceMute(s.me, true, byHost: true);
        await settleGroup(tester);
        expect(find.text('本机把你的麦克风静音了'), findsOneWidget);
        expect(find.descendant(of: _unmute, matching: find.text('取消静音')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('is a live region, so that it is read out when it appears', (tester) async {
      final s = await _inCall(tester);
      s.room.simulateVoiceMute(s.me, true, byHost: true);
      await settleGroup(tester);
      final spoken = tester.widget<Semantics>(
        find.descendant(
          of: _notice,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        ),
      );
      expect(spoken.properties.label, 'This computer muted your microphone');
    });
  });

  group('the call as the interface keeps it', () {
    /// A call of the mock in a room with two others in the voice call, and the
    /// live that reads it and the roster as the page does.
    Future<(VoiceLive, CollabSession, int)> make(WidgetTester tester) async {
      final session = CollabSession();
      addTearDown(session.close);
      final room = session.mockCollaboration;
      room
        ..simulateVoiceJoin(room.simulateJoin('Mia Chen'))
        ..simulateVoiceJoin(room.simulateJoin('Ben Okafor'));
      final client = GroupVoiceClient(session);
      final live = VoiceLive(
        client.sessionVoice(session.sessionId),
        mutedNoticeFor: const Duration(seconds: 2),
        collab: CollaborationLive.of(session),
      );
      addTearDown(live.dispose);
      await live.start();
      await tester.pump();
      expect(live.active, isTrue);
      return (live, session, session.selfId);
    }

    testWidgets('notes a mute that the computer made, once', (tester) async {
      final (live, session, me) = await make(tester);
      final room = session.mockCollaboration;
      expect(live.mutedByHost, isFalse);

      room.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      expect(live.mutedByHost, isTrue);
      expect(live.localMuted, isTrue);

      // Others talking, and the same roster again, are not new.
      room.simulateVoiceLevel(room.state.participants.last.id, 0.05);
      await tester.pump();
      expect(live.mutedByHost, isTrue);

      await tester.pump(const Duration(seconds: 2));
      expect(live.mutedByHost, isFalse);
      // Still muted by the computer: told once for one muting.
      room.simulateVoiceLevel(room.state.participants.last.id, 0.001);
      await tester.pump();
      expect(live.mutedByHost, isFalse);
      expect(room.state.byId(me)!.voiceMutedByHost, isTrue);

      // A new muting is a new line.
      room.simulateVoiceMute(me, false);
      await tester.pump();
      room.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      expect(live.mutedByHost, isTrue);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('does not note a mute that this side asked for', (tester) async {
      final (live, session, me) = await make(tester);
      await live.toggleMute();
      await tester.pump();
      expect(live.localMuted, isTrue);
      expect(session.mockCollaboration.state.byId(me)!.voiceMuted, isTrue);
      expect(live.mutedByHost, isFalse);
      await live.toggleMute();
      expect(live.mutedByHost, isFalse);
    });

    testWidgets('does not note a mute that the roster does not call the computer\'s', (
      tester,
    ) async {
      final (live, session, me) = await make(tester);
      // The microphone turns off from outside this live, and nothing says by whom.
      session.mockCollaboration.simulateVoiceMute(me, true);
      await tester.pump();
      expect(live.localMuted, isTrue);
      expect(live.mutedByHost, isFalse);
    });

    testWidgets('lets go of it when the computer unmutes, or the call ends', (tester) async {
      final (live, session, me) = await make(tester);
      final room = session.mockCollaboration;
      room.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      room.simulateVoiceMute(me, false);
      await tester.pump();
      expect(live.mutedByHost, isFalse);

      room.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      expect(live.mutedByHost, isTrue);
      await live.hangUp();
      await tester.pump();
      expect(live.mutedByHost, isFalse);
      await tester.pump(const Duration(seconds: 9));
    });

    testWidgets('lets go of it when this side answers it by unmuting', (tester) async {
      final (live, session, me) = await make(tester);
      session.mockCollaboration.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      expect(live.mutedByHost, isTrue);
      await live.toggleMute();
      expect(live.mutedByHost, isFalse);
      expect(live.localMuted, isFalse);
    });

    testWidgets('is not news when it was in force before this live looked', (tester) async {
      final session = CollabSession();
      addTearDown(session.close);
      final room = session.mockCollaboration;
      room
        ..simulateVoiceJoin(room.simulateJoin('Mia Chen'))
        ..simulateVoiceJoin(session.selfId)
        ..simulateVoiceMute(session.selfId, true, byHost: true);
      final live = VoiceLive(
        GroupVoiceClient(session).sessionVoice(session.sessionId),
        collab: CollaborationLive.of(session),
      );
      addTearDown(live.dispose);
      await tester.pump();
      expect(live.mutedByHost, isFalse);
    });

    testWidgets('is a notice only in a session of several people', (tester) async {
      final (live, session, me) = await make(tester);
      session.mockCollaboration.simulateVoiceMute(me, true, byHost: true);
      await tester.pump();
      expect(live.noticeShown, isFalse);
      expect(live.noticeShownIn(group: false), isFalse);
      expect(live.noticeShownIn(group: true), isTrue);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('reads nothing from a call of a live that has no roster', (tester) async {
      final session = FakeVoiceSession()..active();
      final live = VoiceLive(session, mutedNoticeFor: const Duration(seconds: 2));
      addTearDown(live.dispose);
      await tester.pump();
      // Without a roster the microphone state alone says nothing of who muted it.
      session.active(localMuted: true);
      await tester.pump();
      expect(live.localMuted, isTrue);
      expect(live.mutedByHost, isFalse);
    });
  });
}
