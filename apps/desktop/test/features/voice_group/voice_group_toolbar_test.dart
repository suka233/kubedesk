import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/collaboration/voice_marks.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '../collaboration/_collab_harness.dart';
import '../voice/_voice_fakes.dart';
import '_group_harness.dart';

final _start = find.byKey(const ValueKey('voice-toolbar-start'));
final _join = find.byKey(const ValueKey('voice-toolbar-join'));
final _call = find.byKey(const ValueKey('voice-toolbar-call'));
final _count = find.byKey(const ValueKey('voice-toolbar-count'));
final _mute = find.byKey(const ValueKey('voice-mute'));
final _hangUp = find.byKey(const ValueKey('voice-hang-up'));
final _badge = find.byKey(const ValueKey('session-voice-badge'));

String _tooltipOf(WidgetTester tester, Finder of) =>
    tester.widget<Tooltip>(find.descendant(of: of, matching: find.byType(Tooltip)).first).message!;

String _tooltipAround(WidgetTester tester, Finder child) =>
    tester.widget<Tooltip>(find.ancestor(of: child, matching: find.byType(Tooltip)).first).message!;

void main() {
  group('the voice button of a session of several people', () {
    testWidgets('is the plain microphone while nobody is in the call', (tester) async {
      await pumpGroup(tester);
      expect(_start, findsOneWidget);
      expect(_join, findsNothing);
      expect(_call, findsNothing);
    });

    testWidgets('says that voice is in progress, with the people in it, when others are', (
      tester,
    ) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      expect(_join, findsOneWidget);
      expect(_start, findsNothing);
      expect(find.descendant(of: _join, matching: find.text('Voice in progress')), findsOne);
      expect(find.descendant(of: _join, matching: find.text('2 people')), findsOne);
      expect(_tooltipOf(tester, _join), '2 people are in the voice call. Click to join');
    });

    testWidgets('counts one person in the singular and follows people coming and going', (
      tester,
    ) async {
      final s = await pumpGroup(tester, others: 3);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      expect(find.descendant(of: _join, matching: find.text('1 person')), findsOne);
      expect(_tooltipOf(tester, _join), '1 person is in the voice call. Click to join');

      s.room.simulateVoiceJoin(s.ids[2]);
      await settleGroup(tester);
      expect(find.descendant(of: _join, matching: find.text('2 people')), findsOne);

      s.room.simulateVoiceLeave(s.ids[0]);
      s.room.simulateVoiceLeave(s.ids[2]);
      await settleGroup(tester);
      // Nobody is left: the call is over and the button is the plain one again.
      expect(_join, findsNothing);
      expect(_start, findsOneWidget);
    });

    testWidgets('has bars that stand still until somebody talks', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      VoiceWave wave() =>
          tester.widget<VoiceWave>(find.descendant(of: _join, matching: find.byType(VoiceWave)));
      expect(wave().active, isFalse);

      s.room.simulateVoiceLevel(s.ids[0], 0.06);
      await settleGroup(tester);
      expect(wave().active, isTrue);

      s.room.simulateVoiceLevel(s.ids[0], 0.001);
      await settleGroup(tester);
      expect(wave().active, isFalse);
    });

    testWidgets('joins with one press, and then is the call with the people counted', (
      tester,
    ) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);

      await tester.tap(_join);
      await settleGroup(tester);
      expect(s.voice.log, ['call']);
      expect(_join, findsNothing);
      expect(_call, findsOneWidget);
      expect(find.descendant(of: _call, matching: find.text('3 people')), findsOne);
      expect(s.state.self!.inVoice, isTrue);
      expect(s.state.inCall.length, 3);
      // The way out says what it does.
      expect(_tooltipAround(tester, _hangUp), 'Leave voice');
    });

    testWidgets('mutes and unmutes this side, which the roster shows', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await tester.tap(_join);
      await settleGroup(tester);

      await tester.tap(_mute);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'mute 1 true']);
      expect(s.state.self!.voiceMuted, isTrue);
      expect(s.state.self!.voiceMark, VoiceMark.muted);
      expect(find.byIcon(Icons.mic_off_rounded), findsWidgets);

      await tester.tap(_mute);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'mute 1 true', 'mute 1 false']);
      expect(s.state.self!.voiceMuted, isFalse);
    });

    testWidgets('leaves, and the call goes on for the others', (tester) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      await tester.tap(_join);
      await settleGroup(tester);

      await tester.tap(_hangUp);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'hangUp 1']);
      expect(_call, findsNothing);
      // The two others are still in it, so the button invites to join again.
      expect(s.state.voiceActive, isTrue);
      expect(_join, findsOneWidget);
      expect(find.descendant(of: _join, matching: find.text('2 people')), findsOne);
      // Nothing of how it ended: this side left, it is not news.
      expect(find.byKey(const ValueKey('voice-end-dismiss')), findsNothing);
    });

    testWidgets('goes back to the plain microphone when the last one leaves', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await tester.tap(_join);
      await settleGroup(tester);

      s.room.simulateVoiceLeave(s.ids[0]);
      await settleGroup(tester);
      expect(_call, findsOneWidget);
      expect(find.descendant(of: _call, matching: find.text('1 person')), findsOne);

      await tester.tap(_hangUp);
      await settleGroup(tester);
      expect(s.state.voiceActive, isFalse);
      expect(_join, findsNothing);
      expect(_start, findsOneWidget);
    });

    testWidgets('shows the progress and a way out while joining', (tester) async {
      // The mock has no step between ringing and being in the call: this one is told by hand.
      final client = FakeVoiceClient();
      final s = await pumpGroup(tester, voiceClient: client);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      // The core takes its time: the call is set up but not on yet.
      client
          .of(s.session.sessionId)
          .emit(const VoiceCallState(id: 1, phase: VoicePhase.connecting));
      await settleGroup(tester);
      expect(find.byKey(const ValueKey('voice-toolbar-calling')), findsOneWidget);
      expect(_join, findsNothing);
      expect(_tooltipAround(tester, _hangUp), 'Leave voice');
    });

    testWidgets('asks about the microphone first, like a call does', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      s.permission = MicrophonePermission.denied;
      await tester.tap(_join);
      await settleGroup(tester);
      expect(s.voice.log, isEmpty);
      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(_join, findsOneWidget);
    });

    testWidgets('is not there without the permission to talk, even while others are', (
      tester,
    ) async {
      final s = await pumpGroup(tester, voiceAllowed: false);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      expect(_join, findsNothing);
      expect(_start, findsNothing);
      expect(_call, findsNothing);
    });

    testWidgets('speaks Chinese', (tester) async {
      final s = await pumpGroup(tester, locale: const Locale('zh'));
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      expect(find.descendant(of: _join, matching: find.text('语音进行中')), findsOne);
      expect(find.descendant(of: _join, matching: find.text('2 人')), findsOne);
      expect(_tooltipOf(tester, _join), '2 人在语音中，点一下加入');

      await tester.tap(_join);
      await settleGroup(tester);
      expect(find.descendant(of: _call, matching: find.text('3 人')), findsOne);
      expect(_tooltipAround(tester, _hangUp), '退出语音');
    });

    for (final brightness in Brightness.values) {
      testWidgets('fits the toolbar in a narrow window (${brightness.name})', (tester) async {
        final s = await pumpGroup(
          tester,
          size: const Size(900, 600),
          brightness: brightness,
          locale: const Locale('zh'),
        );
        s.room.simulateVoiceJoin(s.ids[0]);
        await settleGroup(tester);
        expect(tester.takeException(), isNull);
        await tester.tap(_join);
        await settleGroup(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('the badge in the corner of the picture', () {
    setUp(() {
      final now = DateTime(2026, 11, 20, 10);
      SecondClock.source = () => now;
    });
    tearDown(() => SecondClock.source = DateTime.now);

    /// The toolbar slides away and leaves its handle.
    Future<void> tuckAway(WidgetTester tester, CollabSession session) async {
      SessionViewState.of(session)
        ..toolbarPinned = false
        ..toolbarCollapsed = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('is not said a second time while the toolbar has the call of several people', (
      tester,
    ) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      expect(_badge, findsNothing);
      await tester.tap(_join);
      await settleGroup(tester);
      expect(_call, findsOneWidget);
      // The toolbar says how long it lasts and how many are in it: one place for it.
      expect(find.descendant(of: _call, matching: find.text('00:00')), findsOneWidget);
      expect(_badge, findsNothing);
      expect(find.textContaining('In call'), findsNothing);
    });

    testWidgets('comes while the toolbar is tucked away, and goes when it comes back', (
      tester,
    ) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await tester.tap(_join);
      await settleGroup(tester);
      expect(_badge, findsNothing);

      await tuckAway(tester, s.session);
      expect(_badge, findsOneWidget);
      expect(find.text('In call 00:00'), findsOneWidget);
      // It says it in the corner, where it is nearest to the top.
      expect(tester.getTopLeft(_badge).dy, lessThan(40));

      SessionViewState.of(s.session).toolbarCollapsed = false;
      SessionViewState.of(s.session).toolbarPinned = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(_badge, findsNothing);
      expect(_call, findsOneWidget);
    });

    testWidgets('is the same in a call between two: both say it', (tester) async {
      final session = CollabSession();
      addTearDown(session.close);
      final client = FakeVoiceClient();
      await pumpGroupPage(tester, session, client);
      client.of(session.sessionId).active();
      await settleGroup(tester);
      expect(_call, findsOneWidget);
      expect(_badge, findsOneWidget);
      expect(find.text('In call 00:00'), findsOneWidget);
    });

    for (final (language, text, muted) in [
      ('en', 'In call 00:00', 'In call 00:00, you are muted'),
      ('zh', '通话中 00:00', '通话中 00:00，你已静音'),
    ]) {
      testWidgets('has no middle dot and puts the parts with a comma ($language)', (
        tester,
      ) async {
        final session = CollabSession();
        addTearDown(session.close);
        final client = FakeVoiceClient();
        await pumpGroupPage(tester, session, client, locale: Locale(language));
        final call = client.of(session.sessionId)..active();
        await settleGroup(tester);
        expect(find.text(text), findsOneWidget);
        call.active(localMuted: true);
        await settleGroup(tester);
        expect(find.text(muted), findsOneWidget);
        expect(find.descendant(of: _badge, matching: find.textContaining('·')), findsNothing);
      });
    }
  });

  group('a session of one person', () {
    testWidgets('has the voice button and call that it always had', (tester) async {
      final session = CollabSession();
      addTearDown(session.close);
      final client = FakeVoiceClient();
      await pumpGroupPage(tester, session, client);
      expect(_start, findsOneWidget);
      expect(_join, findsNothing);

      client.of(session.sessionId).active();
      await settleGroup(tester);
      expect(_call, findsOneWidget);
      // No count and no leaving: it is a call between two.
      expect(_count, findsNothing);
      expect(_tooltipAround(tester, _hangUp), 'Hang up');
    });
  });
}
