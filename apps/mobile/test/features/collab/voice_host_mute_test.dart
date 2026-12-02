// What the voice call of a session says about the computer muting this phone's microphone: it
// comes from the room (the flag on this phone's own entry), never from the microphone of the
// call itself.
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';
import 'package:kubedesk_mobile/features/session/session_voice.dart';

import '../../support/collab_room.dart';
import '../../support/voice_fakes.dart';

class _Rig {
  _Rig({this.beforeLive}) {
    ids = fillRoom(session);
    beforeLive?.call(this);
    collab = SessionCollab(session.collaboration!);
    call = MockVoice((id, hosted) => true, roomFor: (id, hosted) => room).sessionVoice('s1');
    live = VoiceLive(call, collab: collab);
  }

  /// Runs on the room before the session looks at it.
  final void Function(_Rig rig)? beforeLive;
  final session = CollabTestSession();
  late final Map<String, int> ids;
  late final SessionCollab collab;
  late final MockVoiceSession call;
  late final VoiceLive live;

  MockSessionCollaboration get room => session.room;
  int get me => session.meId;
  int get mira => ids['Mira']!;

  /// Joins the call of Mira and the phone, as the phone does by itself.
  Future<void> join(WidgetTester tester) async {
    room.simulateVoiceJoin(mira);
    await live.start();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    live.dispose();
    collab.dispose();
    await session.close();
    await tester.pump(const Duration(seconds: 10));
  }
}

void main() {
  testWidgets('has no note before anything was done to the microphone', (tester) async {
    final rig = _Rig();
    await rig.join(tester);
    expect(rig.live.active, isTrue);
    expect(rig.live.mutedByHost, isFalse);
    await rig.close(tester);
  });

  testWidgets('comes when the room says the computer muted the phone, and goes when it stops', (
    tester,
  ) async {
    final rig = _Rig();
    await rig.join(tester);
    var told = 0;
    rig.live.addListener(() => told++);
    rig.room.simulateVoiceMute(rig.me, true, byHost: true);
    await tester.pump();
    expect(rig.live.mutedByHost, isTrue);
    expect(rig.live.localMuted, isTrue);
    expect(told, greaterThan(0));
    // The phone unmutes: the computer's mute is over, and so is the note.
    await rig.live.toggleMute();
    await tester.pump();
    expect(rig.live.mutedByHost, isFalse);
    expect(rig.live.localMuted, isFalse);
    // The next mute is news again.
    rig.room.simulateVoiceMute(rig.me, true, byHost: true);
    await tester.pump();
    expect(rig.live.mutedByHost, isTrue);
    await rig.close(tester);
  });

  testWidgets(
    'goes after eight seconds, or when the person hides it, and stays away for that mute',
    (tester) async {
      final rig = _Rig();
      await rig.join(tester);
      rig.room.simulateVoiceMute(rig.me, true, byHost: true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 7));
      expect(rig.live.mutedByHost, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(rig.live.mutedByHost, isFalse);
      // Other news from the room, the same mute still in effect: no note again.
      rig.room.simulateVoiceLevel(rig.mira, 0.05);
      await tester.pump();
      expect(rig.live.mutedByHost, isFalse);
      // Hidden by hand before the time is up.
      rig.room.simulateVoiceMute(rig.me, false);
      await tester.pump();
      rig.room.simulateVoiceMute(rig.me, true, byHost: true);
      await tester.pump();
      expect(rig.live.mutedByHost, isTrue);
      rig.live.dismissMutedNote();
      expect(rig.live.mutedByHost, isFalse);
      rig.room.simulateVoiceLevel(rig.mira, 0.001);
      await tester.pump();
      expect(rig.live.mutedByHost, isFalse);
      await rig.close(tester);
    },
  );

  testWidgets('goes when the microphone is still off but the mute is the phone\'s own now', (
    tester,
  ) async {
    final rig = _Rig();
    await rig.join(tester);
    rig.room.simulateVoiceMute(rig.me, true, byHost: true);
    await tester.pump();
    expect(rig.live.mutedByHost, isTrue);
    // Nothing changes for the microphone of the call: it was off and it is off.
    rig.room.simulateVoiceMute(rig.me, true);
    await tester.pump();
    expect(rig.live.localMuted, isTrue);
    expect(rig.live.mutedByHost, isFalse);
    await rig.close(tester);
  });

  testWidgets('is not told for a microphone that went off without the flag', (tester) async {
    final rig = _Rig();
    await rig.join(tester);
    // This phone switching its microphone off from somewhere else, or any mute the room does not
    // blame on the computer, is not a note.
    rig.room.simulateVoiceMute(rig.me, true);
    await tester.pump();
    expect(rig.live.localMuted, isTrue);
    expect(rig.live.mutedByHost, isFalse);
    await rig.close(tester);
  });

  testWidgets('does not read the microphone of the call at all', (tester) async {
    final session = CollabTestSession();
    fillRoom(session);
    final collab = SessionCollab(session.collaboration!);
    final call = FakeVoiceSession()..active();
    final live = VoiceLive(call, collab: collab);
    // The call says muted, with a switch of its own that nobody here made.
    call.active(localMuted: true);
    await tester.pump();
    expect(live.localMuted, isTrue);
    expect(live.mutedByHost, isFalse);
    live.dispose();
    collab.dispose();
    await session.close();
  });

  testWidgets('does not take the mute of another person for the phone\'s', (tester) async {
    final rig = _Rig();
    await rig.join(tester);
    rig.room.simulateVoiceMute(rig.mira, true, byHost: true);
    await tester.pump();
    expect(rig.collab.person(rig.mira)!.voiceMutedByHost, isTrue);
    expect(rig.live.mutedByHost, isFalse);
    await rig.close(tester);
  });

  testWidgets('is not news when the mute was already in effect as the call was set up', (
    tester,
  ) async {
    final rig = _Rig(
      beforeLive: (rig) => rig.room
        ..simulateVoiceJoin(rig.mira)
        ..simulateVoiceJoin(rig.me)
        ..simulateVoiceMute(rig.me, true, byHost: true),
    );
    await tester.pump();
    expect(rig.collab.self!.voiceMutedByHost, isTrue);
    expect(rig.live.mutedByHost, isFalse);
    await rig.close(tester);
  });

  testWidgets('works where the session has no room: no note, and the call is the same', (
    tester,
  ) async {
    final call = FakeVoiceSession()..active();
    final live = VoiceLive(call);
    call.active(localMuted: true);
    await tester.pump();
    expect(live.localMuted, isTrue);
    expect(live.mutedByHost, isFalse);
    live.dispose();
  });
}
