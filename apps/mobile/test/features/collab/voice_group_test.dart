import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/collab/collab_avatar.dart';
import 'package:kubedesk_mobile/features/collab/voice_marks.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../../support/voice_follow_support.dart';

const zh = AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh);

Finder get joinCard => find.byKey(const ValueKey('voice-join'));
Finder get halo => find.byKey(const ValueKey('speaking-halo'));
Finder get micBadge => find.byKey(const ValueKey('voice-badge-muted'));
Finder get note => find.byKey(const ValueKey('voice-muted-note'));
Finder get unmute => find.byKey(const ValueKey('voice-muted-unmute'));
Finder get hangUp => find.byKey(const ValueKey('voice-hang-up'));

/// Opens the list of people from the bar.
Future<void> openList(WidgetTester tester) async {
  await tester.tap(pill);
  await later(tester, 500);
}

void main() {
  setUp(resetSessionCoach);

  group('a single controller', () {
    testWidgets('has the call it always had: no offer, no count, "Hang up"', (tester) async {
      final env = await openGroup(tester, others: 0);
      // Somebody else is in a call: with one controller that is not a group call at all.
      await env.voice.peerSide.call();
      env.voice.peerSide.simulatePeerAnswer();
      await later(tester);
      expect(joinCard, findsNothing);
      expect(find.byKey(const ValueKey('voice-group-count')), findsNothing);
      expect(find.text('Hang up'), findsNothing);
      expect(find.byTooltip('Hang up'), findsOneWidget);
      expect(find.byTooltip('Leave voice'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('has no voice marks and no voice section', (tester) async {
      await openGroup(tester, others: 0);
      expect(pill, findsNothing);
      expect(halo, findsNothing);
      await leavePage(tester);
    });
  });

  group('the offer to join', () {
    testWidgets('appears while others are in the call and this phone is not', (tester) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) {
          s.room.simulateVoiceJoin(ids['Mira']!);
          s.room.simulateVoiceJoin(ids['Jun']!);
        },
      );
      expect(joinCard, findsOneWidget);
      expect(find.text('Voice in progress'), findsOneWidget);
      expect(find.text('2 people'), findsOneWidget);
      expect(find.text('Join voice'), findsOneWidget);
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(
        find.bySemanticsLabel('2 people are in the voice call. Tap to join'),
        findsOneWidget,
      );
      handle.dispose();
      expect(env.voice.log, isEmpty);
      await leavePage(tester);
    });

    testWidgets('says one person with the singular', (tester) async {
      await openGroup(tester, prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!));
      expect(find.text('1 person'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('is as high as a finger', (tester) async {
      await openGroup(
        tester,
        size: kSmallPhone,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      expect(tester.getSize(joinCard).height, greaterThanOrEqualTo(44));
      await leavePage(tester);
    });

    testWidgets('is not there while nobody is in a call', (tester) async {
      await openGroup(tester);
      expect(joinCard, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is not there where voice is not allowed or does not work', (tester) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      expect(joinCard, findsOneWidget);
      env.session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.voice),
      );
      await later(tester);
      expect(joinCard, findsNothing);
      await leavePage(tester);

      await openGroup(
        tester,
        voiceWorks: false,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      expect(joinCard, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is there only while several people are on the computer', (tester) async {
      final env = await openGroup(
        tester,
        others: 1,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      expect(joinCard, findsOneWidget);
      env.room.simulateLeave(idOf(env.session, 'Mira'));
      await later(tester);
      expect(joinCard, findsNothing);
      await leavePage(tester);
    });

    testWidgets('joins with one tap, and the call then shows the people in it', (tester) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      await tester.tap(joinCard);
      await later(tester);
      expect(env.voice.log, ['call']);
      expect(joinCard, findsNothing);
      expect(find.byKey(const ValueKey('voice-group-count')), findsOneWidget);
      expect(find.text('2 people'), findsOneWidget);
      expect(env.room.state.participants.firstWhere((p) => p.id == env.meId).inVoice, isTrue);
      await leavePage(tester);
    });

    testWidgets('asks about the microphone first, like any call', (tester) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      env.voice.permission = MicrophonePermission.notDetermined;
      await tester.tap(joinCard);
      await later(tester);
      expect(env.voice.log, isEmpty);
      expect(find.byKey(const ValueKey('voice-mic-continue')), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('comes back when this phone leaves and others stay, and goes with the last', (
      tester,
    ) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      await tester.tap(joinCard);
      await later(tester);
      await tester.tap(hangUp);
      await later(tester);
      expect(env.voice.log, ['call', 'hangUp 1']);
      expect(joinCard, findsOneWidget);
      env.room.simulateVoiceLeave(idOf(env.session, 'Mira'));
      await later(tester);
      expect(joinCard, findsNothing);
      await leavePage(tester);
    });

    testWidgets('says the same in Chinese', (tester) async {
      await openGroup(
        tester,
        settings: zh,
        prepare: (s, ids) {
          s.room.simulateVoiceJoin(ids['Mira']!);
          s.room.simulateVoiceJoin(ids['Jun']!);
        },
      );
      expect(find.text('语音进行中'), findsOneWidget);
      expect(find.text('2 人'), findsOneWidget);
      expect(find.text('加入语音'), findsOneWidget);
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel('2 人在语音中，点一下加入'), findsOneWidget);
      handle.dispose();
      await leavePage(tester);
    });

    testWidgets('sits in the options sheet too, where a tap joins', (tester) async {
      final env = await openGroup(
        tester,
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      final row = find.byKey(const ValueKey('session-voice-entry'));
      await tester.dragUntilVisible(row, find.byType(ListView).first, const Offset(0, -80));
      await later(tester);
      expect(find.text('1 person is in the voice call. Tap to join'), findsOneWidget);
      await tester.tap(row);
      await later(tester, 500);
      expect(env.voice.log, ['call']);
      await leavePage(tester);
    });
  });

  group('the call this phone has joined', () {
    Future<SessionEnv> joined(WidgetTester tester, {AppSettings? settings}) async {
      final env = await openGroup(
        tester,
        settings: settings ?? const AppSettings(serverAddress: kTestServer),
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      await tester.tap(joinCard);
      await later(tester);
      return env;
    }

    testWidgets('has the green bar with the count, and the button leaves', (tester) async {
      await joined(tester);
      expect(find.byKey(const ValueKey('voice-elapsed')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-group-count')), findsOneWidget);
      expect(find.byTooltip('Leave voice'), findsOneWidget);
      expect(find.byTooltip('Hang up'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('mutes and unmutes, and the room sees it', (tester) async {
      final env = await joined(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(env.voice.log.last, 'mute 1 true');
      expect(env.room.state.participants.firstWhere((p) => p.id == env.meId).voiceMuted, isTrue);
      expect(find.text('You are muted'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(env.voice.log.last, 'mute 1 false');
      expect(find.text('You are muted'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('leaves for itself only: the others stay in the call', (tester) async {
      final env = await joined(tester);
      await tester.tap(hangUp);
      await later(tester);
      expect(env.room.state.voiceActive, isTrue);
      expect(env.room.state.participants.firstWhere((p) => p.id == env.meId).inVoice, isFalse);
      await leavePage(tester);
    });

    testWidgets('does not tell about a mute it made itself', (tester) async {
      final env = await joined(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(env.voice.state!.localMuted, isTrue);
      expect(find.byKey(const ValueKey('voice-muted-note')), findsNothing);
      await leavePage(tester);
    });
  });

  group('being muted by the computer', () {
    Future<SessionEnv> joined(WidgetTester tester, {AppSettings? settings}) async {
      final env = await openGroup(
        tester,
        settings: settings ?? const AppSettings(serverAddress: kTestServer),
        prepare: (s, ids) => s.room.simulateVoiceJoin(ids['Mira']!),
      );
      await tester.tap(joinCard);
      await later(tester);
      return env;
    }

    /// What the room says about this phone's microphone.
    CollaborationParticipant me(SessionEnv env) =>
        env.room.state.participants.firstWhere((p) => p.id == env.meId);

    testWidgets('tells with a button to unmute, and the button does', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(note, findsOneWidget);
      expect(find.text('This computer muted your microphone'), findsOneWidget);
      expect(find.text('Unmute'), findsOneWidget);
      // The call bar stays muted, so the state is still plain after the note has gone.
      expect(find.text('You are muted'), findsOneWidget);
      await tester.tap(unmute);
      await later(tester);
      expect(env.voice.log.last, 'mute 1 false');
      expect(note, findsNothing);
      expect(find.text('You are muted'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('goes by itself after eight seconds, once for each mute', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(note, findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      expect(note, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await later(tester);
      expect(note, findsNothing);
      // Still muted, and no second note for the same mute.
      expect(env.voice.state!.localMuted, isTrue);
      expect(me(env).voiceMutedByHost, isTrue);
      expect(find.text('You are muted'), findsOneWidget);
      // The room goes on with other news, the same mute still in effect: the note stays away.
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.05);
      await later(tester);
      expect(note, findsNothing);
      // Muted once more after unmuting: a new note.
      env.room.simulateVoiceMute(env.meId, false);
      await later(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(note, findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('is not told for a mute this phone made itself', (tester) async {
      final env = await joined(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(env.voice.state!.localMuted, isTrue);
      expect(me(env).voiceMutedByHost, isFalse);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is not told for a mute the room reports without the computer being the cause', (
      tester,
    ) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true);
      await later(tester);
      // The microphone is off in the call bar, and nobody blames the computer for it.
      expect(env.voice.state!.localMuted, isTrue);
      expect(find.text('You are muted'), findsOneWidget);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is not told again for a mute of this phone after it unmuted itself', (
      tester,
    ) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(note, findsOneWidget);
      await tester.tap(unmute);
      await later(tester);
      expect(me(env).voiceMutedByHost, isFalse);
      // Then the phone mutes itself: the computer's mute is long gone, so is the note.
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(env.voice.state!.localMuted, isTrue);
      expect(me(env).voiceMutedByHost, isFalse);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('goes when the room no longer holds the computer\'s mute against the phone, '
        'though the microphone stays off', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(note, findsOneWidget);
      // The phone's own choice to stay muted takes the mute over: the microphone is still off,
      // and only the flag of the computer changed.
      env.room.simulateVoiceMute(env.meId, true);
      await later(tester);
      expect(env.voice.state!.localMuted, isTrue);
      expect(note, findsNothing);
      expect(find.text('You are muted'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('a mute the computer made while the phone had muted itself leaves no note', (
      tester,
    ) async {
      final env = await joined(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      // The computer mutes a microphone that is already off: the phone's own mute stands.
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(me(env).voiceMutedByHost, isFalse);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('goes when this phone unmutes by itself', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await later(tester);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('goes when the call ends', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      await tester.tap(hangUp);
      await later(tester);
      expect(note, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is neutral, not an error: no red and no warning colour', (tester) async {
      final env = await joined(tester);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      final t = tester.element(note).kd;
      final box = tester
          .widgetList<Container>(find.descendant(of: note, matching: find.byType(Container)))
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.border != null);
      expect((box.border! as Border).top.color, t.accent.withValues(alpha: 0.45));
      final icon = tester.widget<Icon>(
        find.descendant(of: note, matching: find.byIcon(Icons.mic_off_rounded)),
      );
      expect(icon.color, t.accent);
      await leavePage(tester);
    });

    testWidgets('speaks in Chinese', (tester) async {
      final env = await joined(tester, settings: zh);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester);
      expect(find.text('本机把你的麦克风静音了'), findsOneWidget);
      expect(find.text('取消静音'), findsWidgets);
      await leavePage(tester);
    });
  });

  group('the marks on people', () {
    Future<SessionEnv> open(
      WidgetTester tester, {
      AppSettings settings = const AppSettings(serverAddress: kTestServer),
    }) => openGroup(
      tester,
      settings: settings,
      prepare: (s, ids) {
        s.room
          ..simulateVoiceJoin(ids['Mira']!)
          ..simulateVoiceJoin(ids['Jun']!);
      },
    );

    testWidgets('a person who talks has a halo, in the bar and in the list', (tester) async {
      final env = await open(tester);
      expect(halo, findsNothing);
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.05);
      await tester.pump(const Duration(milliseconds: 100));
      expect(halo, findsOneWidget);
      await tester.tap(pill);
      await tester.pump(const Duration(milliseconds: 600));
      expect(halo, findsNWidgets(2));
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.001);
      await tester.pump(const Duration(milliseconds: 100));
      expect(halo, findsNothing);
      await leavePage(tester);
    });

    testWidgets('a person who is in the call and muted has a struck-through microphone', (
      tester,
    ) async {
      final env = await open(tester);
      expect(micBadge, findsNothing);
      env.room.simulateVoiceMute(idOf(env.session, 'Jun'), true);
      await later(tester);
      expect(micBadge, findsOneWidget);
      // Muted: not talking, so no halo even with sound.
      env.room.simulateVoiceLevel(idOf(env.session, 'Jun'), 0.5);
      await later(tester);
      expect(halo, findsNothing);
      await leavePage(tester);
    });

    testWidgets('somebody who listens has nothing on the avatar', (tester) async {
      await open(tester);
      expect(micBadge, findsNothing);
      expect(halo, findsNothing);
      await leavePage(tester);
    });

    testWidgets('the halo reaches no further than four pixels from the avatar', (tester) async {
      final env = await open(tester);
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.05);
      await tester.pump(const Duration(milliseconds: 100));
      // The glow is painted at most `reach` outside the circle it hugs, which is the avatar.
      final ring = tester.widget<SpeakingHalo>(find.byType(SpeakingHalo));
      expect(ring.reach, lessThanOrEqualTo(4));
      expect(ring.diameter, 28);
      await leavePage(tester);
    });

    testWidgets('the halo paints nothing more than four pixels outside the avatar, at its widest', (
      tester,
    ) async {
      const person = CollaborationParticipant(
        id: 2,
        displayName: 'Mira',
        platform: CollaborationPlatform.macos,
        colorIndex: 0,
        kind: CollaborationParticipantKind.remote,
        canInput: true,
        inVoice: true,
        speaking: true,
      );
      final key = GlobalKey();
      await pumpMobileApp(
        tester,
        Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: key,
              child: Container(
                color: Colors.white,
                width: 120,
                height: 120,
                alignment: Alignment.center,
                child: const ParticipantAvatar(
                  participant: person,
                  size: 28,
                  showVoice: true,
                  gap: Colors.white,
                ),
              ),
            ),
          ),
        ),
        devicePixelRatio: 1,
        settle: false,
      );
      // The breath is at its widest after one full swing of 1.1 seconds.
      await tester.pump(const Duration(milliseconds: 1100));
      const scale = 4.0;
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: scale);
        return (image.width, await image.toByteData(format: ui.ImageByteFormat.rawRgba));
      });
      final (width, bytes) = data!;
      var farthest = 0.0;
      for (var y = 0; y < width; y++) {
        for (var x = 0; x < width; x++) {
          final i = (y * width + x) * 4;
          final off =
              (255 - bytes!.getUint8(i)).abs() +
              (255 - bytes.getUint8(i + 1)).abs() +
              (255 - bytes.getUint8(i + 2)).abs();
          if (off < 12) continue;
          final d = math.sqrt(math.pow(x + 0.5 - width / 2, 2) + math.pow(y + 0.5 - width / 2, 2));
          farthest = math.max(farthest, d / scale);
        }
      }
      // The avatar is 28 across: its circle has a radius of 14.
      expect(farthest, lessThanOrEqualTo(14 + 4 + 0.3));
      expect(farthest, greaterThan(14 + 2), reason: 'the halo is drawn at all');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with fewer animations the halo is a still ring and nothing keeps moving', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final env = await open(tester);
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.05);
      await tester.pump(const Duration(milliseconds: 100));
      expect(halo, findsOneWidget);
      // A breathing halo would never let the frames settle.
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      await leavePage(tester);
    });

    testWidgets('people who talk are in front of those who do not, the operator in front of all', (
      tester,
    ) async {
      final env = await openGroup(
        tester,
        others: 4,
        prepare: (s, ids) {
          for (final id in ids.values) {
            s.room.simulateVoiceJoin(id);
          }
        },
      );
      final stack = find.byType(AvatarStack).first;
      List<int> order() => [
        for (final p in tester.widgetList<Positioned>(
          find.descendant(of: stack, matching: find.byType(Positioned)),
        ))
          if (p.key case ValueKey<String>(:final value) when value.startsWith('collab-avatar-'))
            int.parse(value.substring('collab-avatar-'.length)),
      ];
      final mira = idOf(env.session, 'Mira');
      final jun = idOf(env.session, 'Jun');
      final kit = ids(env, 'Dev laptop');
      // Without anybody talking, painted from the back: the last of the people first.
      expect(order().first, isNot(env.meId));
      expect(order().last, env.meId);
      env.room.simulateVoiceLevel(jun, 0.05);
      await tester.pump(const Duration(milliseconds: 50));
      expect(order().indexOf(jun), greaterThan(order().indexOf(kit)));
      expect(order().indexOf(jun), greaterThan(order().indexOf(mira)));
      // The one who operates is in front of the one who talks.
      env.room.simulateHolder(mira);
      await tester.pump(const Duration(milliseconds: 50));
      expect(order().last, mira);
      await leavePage(tester);
    });

    testWidgets('the rows of the list say it too, in words for the screen reader', (tester) async {
      final env = await open(tester);
      env.room.simulateVoiceLevel(idOf(env.session, 'Mira'), 0.05);
      env.room.simulateVoiceMute(idOf(env.session, 'Jun'), true);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(pill);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(ValueKey('voice-status-${idOf(env.session, 'Mira')}')), findsOneWidget);
      expect(find.byTooltip('Talking'), findsOneWidget);
      expect(find.byTooltip('Muted'), findsOneWidget);
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel(RegExp(r'^Mira, macOS, Viewing, Talking')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Jun, Windows, Viewing, Muted')), findsOneWidget);
      // Sam is not in the call: nothing is said about the call in Sam's row.
      expect(
        find.bySemanticsLabel(RegExp(r'^Sam, You, .*(Talking|In the call|Muted)')),
        findsNothing,
      );
      handle.dispose();
      await leavePage(tester);
    });

    testWidgets('a person who listens has the microphone and says "In the call"', (tester) async {
      final env = await open(tester);
      await tester.tap(pill);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byTooltip('In the call'), findsNWidgets(2));
      expect(env.room.state.voiceActive, isTrue);
      await leavePage(tester);
    });
  });

  group('the voice part of the list', () {
    Future<SessionEnv> open(
      WidgetTester tester, {
      AppSettings settings = const AppSettings(serverAddress: kTestServer),
      bool voiceWorks = true,
      Size size = kPhone,
      double textScale = 1,
    }) => openGroup(
      tester,
      settings: settings,
      voiceWorks: voiceWorks,
      size: size,
      textScale: textScale,
      prepare: (s, ids) {
        s.room
          ..simulateVoiceJoin(ids['Mira']!)
          ..simulateVoiceJoin(ids['Jun']!);
      },
    );

    testWidgets('is not there while nobody is in a call', (tester) async {
      await openGroup(tester);
      await openList(tester);
      expect(find.byKey(const ValueKey('voice-panel')), findsNothing);
      await leavePage(tester);
    });

    testWidgets('says the call is on and offers to join; the list closes, the call goes out', (
      tester,
    ) async {
      final env = await open(tester);
      await openList(tester);
      expect(find.text('Voice call in progress, 2 people'), findsOneWidget);
      expect(find.text('This computer has not joined the voice call'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-panel-join')));
      await later(tester, 500);
      expect(env.voice.log, ['call']);
      expect(find.byKey(const ValueKey('voice-panel')), findsNothing);
      expect(find.byKey(const ValueKey('voice-elapsed')), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('has no button where voice is not allowed, and still tells who is in it', (
      tester,
    ) async {
      final env = await open(tester);
      env.session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.voice),
      );
      await later(tester);
      await openList(tester);
      expect(find.text('Voice call in progress, 2 people'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-panel-join')), findsNothing);
      expect(find.byTooltip('In the call'), findsNWidgets(2));
      await leavePage(tester);
    });

    testWidgets('has no button where the other computer has no voice', (tester) async {
      await open(tester, voiceWorks: false);
      await openList(tester);
      expect(find.text('Voice call in progress, 2 people'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-panel-join')), findsNothing);
      await leavePage(tester);
    });

    testWidgets('after joining has mute and leave, and they work', (tester) async {
      final env = await open(tester);
      await tester.tap(joinCard);
      await later(tester);
      await openList(tester);
      expect(find.text('You are in the voice call, 3 people'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-panel-mute')));
      await later(tester);
      expect(env.voice.log.last, 'mute 1 true');
      expect(find.text('Unmute'), findsOneWidget);
      expect(find.byTooltip('Muted'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-panel-mute')));
      await later(tester);
      expect(env.voice.log.last, 'mute 1 false');
      await tester.tap(find.byKey(const ValueKey('voice-panel-leave')));
      await later(tester);
      expect(env.voice.log.last, 'hangUp 1');
      expect(find.text('Voice call in progress, 2 people'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-panel-join')), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('does not say the computer has not joined once it has', (tester) async {
      final env = await open(tester);
      env.room.simulateVoiceJoin(0);
      await later(tester);
      await openList(tester);
      expect(find.text('This computer has not joined the voice call'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('goes when the last one has left', (tester) async {
      final env = await open(tester);
      await openList(tester);
      env.room.simulateVoiceLeave(idOf(env.session, 'Mira'));
      env.room.simulateVoiceLeave(idOf(env.session, 'Jun'));
      await later(tester);
      expect(find.byKey(const ValueKey('voice-panel')), findsNothing);
      await leavePage(tester);
    });

    testWidgets('has buttons as high as a finger', (tester) async {
      final env = await open(tester, size: kSmallPhone);
      await openList(tester);
      final join = find.byKey(const ValueKey('voice-panel-join'));
      await tester.ensureVisible(join);
      await later(tester);
      expect(tester.getSize(join).height, greaterThanOrEqualTo(44));
      await tester.tap(join);
      await later(tester, 500);
      await openList(tester);
      for (final key in const ['voice-panel-mute', 'voice-panel-leave']) {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        await later(tester);
        expect(
          tester.getSize(find.byKey(ValueKey(key))).height,
          greaterThanOrEqualTo(44),
          reason: key,
        );
      }
      expect(env.voice.log, ['call']);
      await leavePage(tester);
    });

    testWidgets('speaks Chinese', (tester) async {
      await open(tester, settings: zh);
      await openList(tester);
      expect(find.text('语音进行中，2 人'), findsOneWidget);
      expect(find.text('本机未加入语音'), findsOneWidget);
      expect(find.text('加入语音'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('voice-panel-join')));
      await later(tester, 500);
      await openList(tester);
      expect(find.text('你在语音中，3 人'), findsOneWidget);
      expect(find.text('退出语音'), findsWidgets);
      await leavePage(tester);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      await open(tester, size: kSmallPhone, textScale: 1.6);
      await openList(tester);
      expect(find.byKey(const ValueKey('voice-panel')), findsOneWidget);
      expect(tester.takeException(), isNull);
      final join = find.byKey(const ValueKey('voice-panel-join'));
      await tester.ensureVisible(join);
      await later(tester);
      await tester.tap(join);
      await later(tester, 500);
      await openList(tester);
      expect(tester.takeException(), isNull);
      await leavePage(tester);
    });
  });
}

int ids(SessionEnv env, String name) => idOf(env.session, name);
