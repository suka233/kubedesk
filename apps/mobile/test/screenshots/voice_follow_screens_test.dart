// Renders reference images of the voice call of several people, of following the one who
// operates, of withdrawing a request for control, and of the second question before a restart:
// the offer to join, the call that was joined, the people with their marks, the voice part of the
// list, the note when the computer muted the phone, each state of the switch that follows the
// operator, the note when the picture goes to another display, the capsule that offers to resume,
// the question about the number of people, and a few on a small screen with large text. It only
// runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/collab/collab_pill.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/collab_room.dart';
import '../support/voice_follow_support.dart';
import '_shot_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// Lets what just happened be built and run [millis]: an animation starts its clock at the second
/// frame after the change.
Future<void> later(WidgetTester tester, int millis) async {
  await tester.pump();
  await tester.pump(ms(16));
  await tester.pump(ms(millis));
}

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
];

CollaborationPoint at(int display, double x, double y) =>
    CollaborationPoint(displayId: display, x: x, y: y);

void main() {
  setUpAll(loadShotFonts);
  setUp(skipSessionCoach);

  for (final (look, language, theme) in _looks) {
    /// Opens a session page on [size] with the room [prepare] sets up.
    Future<(SpySession, RecordingVoice)> open(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      int others = 2,
      double textScale = 1,
      void Function(SpySession session, Map<String, int> ids)? prepare,
    }) async {
      final prefs = MobilePrefs();
      await prefs.setTouchMode(TouchMode.touchpad);
      final session = SpySession();
      final ids = fillRoom(session, others: others);
      prepare?.call(session, ids);
      final voice = RecordingVoice(session.room);
      await startShot(
        tester,
        (_) => SessionPage(session: session, voice: voice),
        account: null,
        language: language,
        theme: theme,
        size: size,
      );
      // startShot lays the app out at the normal text size; take the one asked for.
      if (textScale != 1) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        await tester.pump();
      }
      return (session, voice);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(ms(1500));
    }

    Future<void> openList(WidgetTester tester) async {
      await tester.tap(find.byType(CollabPill));
      await tester.pump(ms(100));
      await tester.pump(ms(500));
    }

    /// A room in which Mira talks, Jun is muted and Dev laptop only listens.
    void callOfThree(SpySession s, Map<String, int> ids) {
      s.room
        ..simulateVoiceJoin(ids['Mira']!)
        ..simulateVoiceJoin(ids['Jun']!)
        ..simulateVoiceJoin(ids['Dev laptop']!)
        ..simulateVoiceMute(ids['Jun']!, true);
    }

    // The offer and the call ---------------------------------------------------

    testWidgets('the offer to join, with a person talking and a person muted $look', (
      tester,
    ) async {
      final (session, _) = await open(tester, others: 3, prepare: callOfThree);
      session.room.simulateVoiceLevel(idOf(session, 'Mira'), 0.05);
      await tester.pump(ms(550));
      await saveShot(tester, 'voice-offer-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the call this phone joined $look', (tester) async {
      final (session, _) = await open(tester, others: 3, prepare: callOfThree);
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      session.room.simulateVoiceLevel(idOf(session, 'Mira'), 0.05);
      await tester.pump(ms(550));
      await saveShot(tester, 'voice-joined-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the computer muted this phone $look', (tester) async {
      final (session, _) = await open(tester, others: 3, prepare: callOfThree);
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      session.room.simulateVoiceMute(session.meId, true, byHost: true);
      await later(tester, 400);
      await saveShot(tester, 'voice-muted-note-$look');
      await close(tester);
    }, skip: !canShoot);

    // The list -----------------------------------------------------------------

    testWidgets('the list with the call going on, not joined $look', (tester) async {
      final (session, _) = await open(
        tester,
        others: 3,
        prepare: (s, ids) {
          callOfThree(s, ids);
          s.room.simulateHolder(ids['Mira']);
        },
      );
      await openList(tester);
      session.room.simulateVoiceLevel(idOf(session, 'Mira'), 0.05);
      await tester.pump(ms(550));
      await saveShot(tester, 'voice-list-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the list with the call joined $look', (tester) async {
      final (session, _) = await open(
        tester,
        others: 3,
        prepare: (s, ids) {
          callOfThree(s, ids);
          s.room.simulateVoiceJoin(0);
        },
      );
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      await openList(tester);
      session.room.simulateVoiceLevel(idOf(session, 'Dev laptop'), 0.05);
      await tester.pump(ms(550));
      await saveShot(tester, 'voice-list-joined-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the list with this phone muted in the call $look', (tester) async {
      final (session, _) = await open(tester, others: 3, prepare: callOfThree);
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      session.room.simulateVoiceMute(session.meId, true);
      await later(tester, 300);
      await openList(tester);
      await saveShot(tester, 'voice-list-muted-$look');
      await close(tester);
    }, skip: !canShoot);

    // Following the operator ---------------------------------------------------

    Future<void> followList(
      WidgetTester tester,
      String name, {
      void Function(SpySession s, Map<String, int> ids)? prepare,
      Future<void> Function(WidgetTester tester, SpySession s)? after,
    }) async {
      final (session, _) = await open(tester, prepare: prepare);
      await after?.call(tester, session);
      await openList(tester);
      await saveShot(tester, 'follow-$name-$look');
      await close(tester);
    }

    testWidgets('follow, following somebody $look', (tester) async {
      await followList(tester, 'other', prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
    }, skip: !canShoot);

    testWidgets('follow, nobody operates $look', (tester) async {
      await followList(tester, 'nobody');
    }, skip: !canShoot);

    testWidgets('follow, I operate $look', (tester) async {
      await followList(tester, 'mine', prepare: (s, ids) => s.room.simulateHolder(s.meId));
    }, skip: !canShoot);

    testWidgets('follow, off $look', (tester) async {
      await followList(
        tester,
        'off',
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
        after: (tester, s) async {
          await s.room.setFollowOperator(false);
          await later(tester, 100);
        },
      );
    }, skip: !canShoot);

    testWidgets('follow, paused $look', (tester) async {
      await followList(
        tester,
        'paused',
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
        after: (tester, s) async {
          // The person picked the other display by hand.
          await tester.tap(find.byIcon(Icons.more_horiz_rounded));
          await later(tester, 500);
          await tester.tap(find.text(language == LanguageSetting.zh ? '显示器' : 'Display').first);
          await later(tester, 500);
          await tester.tap(find.textContaining('Display 2'));
          await later(tester, 500);
          await tester.tapAt(const Offset(195, 20));
          await later(tester, 500);
        },
      );
    }, skip: !canShoot);

    testWidgets('the picture went to another display with the operator $look', (tester) async {
      final (session, _) = await open(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      await tester.pump(ms(250));
      await saveShot(tester, 'follow-switched-$look');
      await tester.pump(const Duration(seconds: 4));
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the capsule that offers to resume $look', (tester) async {
      final (session, _) = await open(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      await tester.tap(find.text(language == LanguageSetting.zh ? '显示器' : 'Display').first);
      await later(tester, 500);
      await tester.tap(find.textContaining('Display 2'));
      await later(tester, 500);
      await tester.tapAt(const Offset(195, 20));
      await later(tester, 500);
      session.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await later(tester, 500);
      await saveShot(tester, 'follow-paused-pill-$look');
      await close(tester);
    }, skip: !canShoot);

    // Withdrawing a request, and the second question ------------------------------

    testWidgets('waiting for the answer to a request, with the button to withdraw $look', (
      tester,
    ) async {
      await open(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      await openList(tester);
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      // Not settled: the wait for an answer has a spinner that never stops.
      await tester.pump(ms(100));
      await tester.pump(ms(400));
      await saveShot(tester, 'cancel-request-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the question before a restart, asked again $look', (tester) async {
      final (session, _) = await open(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      session.spy.joinBeforeConfirm.add(['Late']);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      final power = find.text(language == LanguageSetting.zh ? '电源' : 'Power');
      await tester.dragUntilVisible(power, find.byType(ListView).first, const Offset(0, -120));
      await later(tester, 300);
      await tester.tap(power);
      await later(tester, 400);
      await tester.tap(find.text(language == LanguageSetting.zh ? '重启' : 'Restart'));
      await later(tester, 400);
      await tester.tap(
        find.widgetWithText(FilledButton, language == LanguageSetting.zh ? '重启' : 'Restart'),
      );
      await later(tester, 500);
      await saveShot(tester, 'power-recheck-$look');
      await close(tester);
    }, skip: !canShoot);

    // A small screen and large text ----------------------------------------------

    testWidgets('small screen, the offer and the list $look', (tester) async {
      final (session, _) = await open(
        tester,
        size: const Size(320, 640),
        others: 3,
        prepare: callOfThree,
      );
      session.room.simulateVoiceLevel(idOf(session, 'Mira'), 0.05);
      await tester.pump(ms(550));
      await saveShot(tester, 'small-voice-offer-$look');
      await openList(tester);
      await saveShot(tester, 'small-voice-list-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('small screen, large text, the offer, the call and the capsule $look', (
      tester,
    ) async {
      final (session, _) = await open(
        tester,
        size: const Size(320, 640),
        others: 3,
        textScale: 1.4,
        prepare: (s, ids) {
          callOfThree(s, ids);
          s.room.simulateHolder(ids['Mira']);
        },
      );
      await tester.pump(ms(100));
      await saveShot(tester, 'small-large-offer-$look');
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      session.room.simulateVoiceMute(session.meId, true, byHost: true);
      await later(tester, 400);
      await saveShot(tester, 'small-large-call-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('small screen, large text, the capsule that offers to resume $look', (
      tester,
    ) async {
      final (session, _) = await open(
        tester,
        size: const Size(320, 640),
        others: 3,
        textScale: 1.4,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      await tester.tap(find.text(language == LanguageSetting.zh ? '显示器' : 'Display').first);
      await later(tester, 500);
      await tester.tap(find.textContaining('Display 2'));
      await later(tester, 500);
      await tester.tapAt(const Offset(160, 20));
      await later(tester, 500);
      session.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await later(tester, 500);
      await saveShot(tester, 'small-large-capsule-$look');
      await close(tester);
    }, skip: !canShoot);
  }
}
