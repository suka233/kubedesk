import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/follow_live.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../session/_harness.dart';
import '_collab_harness.dart';

const _button = ValueKey('collab-button');
const _switch = ValueKey('follow-switch');
const _pill = ValueKey('follow-pill');
const _pillResume = ValueKey('follow-pill-resume');
const _rowResume = ValueKey('follow-row-resume');

CollaborationPoint _at(int display, [double x = 0.5, double y = 0.5]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

/// A session with [count] others in it before the page opens. Returns their IDs.
(CollabSession, List<int>) _group(int count) {
  final s = CollabSession();
  final ids = [
    for (var i = 0; i < count; i++)
      s.mockCollaboration.simulateJoin(
        const ['Mia Chen', 'Ben Okafor', 'Ada Lin'][i],
        platform: CollaborationPlatform.windows,
      ),
  ];
  return (s, ids);
}

/// Lets the time pass in which following waits and the picture changes.
Future<void> _wait(WidgetTester tester, int milliseconds) async {
  await tester.pump(Duration(milliseconds: milliseconds));
  await tester.pump();
}

/// Lets every notice and timer of the scene run out, so that nothing is pending.
Future<void> _finish(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
}

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(_button));
  await tester.pumpAndSettle();
}

Future<void> _chooseDisplay(WidgetTester tester, int id) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('display-item-$id')));
  await tester.pumpAndSettle();
}

FollowLive _follow(CollabSession s) => CollaborationLive.of(s)!.follow;

String _status(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('follow-status'))).data!;

void main() {
  group('the row of the roster', () {
    testWidgets('is on by default, and says whom the picture follows', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('Follow the operator'), findsOneWidget);
      expect(tester.widget<Switch>(find.byKey(_switch)).value, isTrue);
      expect(_status(tester), 'Following Mia Chen');
      await _finish(tester);
    });

    testWidgets('says it in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      await _openPanel(tester);
      expect(find.text('跟随操作者'), findsOneWidget);
      expect(_status(tester), '正在跟随 Mia Chen');
      await _finish(tester);
    });

    testWidgets('has a sentence for every way following can stand', (tester) async {
      final (s, ids) = _group(2);
      final room = s.mockCollaboration;
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      // Nobody operates: the picture stays put.
      expect(_status(tester), 'The view stays put while no one is operating');
      room
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await settle(tester);
      expect(_status(tester), 'Following Mia Chen');
      room.simulateHolder(s.selfId);
      await settle(tester);
      expect(_status(tester), 'You are operating, so you are not following anyone');
      room.simulateLocalActivity(duration: const Duration(seconds: 1));
      await settle(tester);
      expect(_status(tester), 'Following this computer');
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byKey(_switch)).value, isFalse);
      expect(_status(tester), 'With this off, the view never switches by itself');
      await _finish(tester);
    });

    testWidgets('the switch tells the computer, and so does a tap on the row', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(s.spy.log.where((e) => e.startsWith('follow')), ['follow false']);
      expect(s.mockCollaboration.state.followOperator, isFalse);
      await tester.tap(find.byKey(const ValueKey('follow-row')));
      await tester.pumpAndSettle();
      expect(s.spy.log.where((e) => e.startsWith('follow')), ['follow false', 'follow true']);
      expect(tester.widget<Switch>(find.byKey(_switch)).value, isTrue);
      await _finish(tester);
    });

    testWidgets('is one switch for a screen reader, with its state in words', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      final handle = tester.ensureSemantics();
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      final node = tester.getSemantics(find.byKey(_switch));
      expect(node.label, 'Follow the operator');
      expect(node.value, 'Following Mia Chen');
      expect(
        node,
        isSemantics(
          hasToggledState: true,
          isToggled: true,
          label: 'Follow the operator',
          value: 'Following Mia Chen',
        ),
      );
      handle.dispose();
      await _finish(tester);
    });

    testWidgets('a failed change is a toast, and the switch stays as it was', (tester) async {
      final s = CollabSession(room: _FlakyFollow());
      final mia = s.mockCollaboration.simulateJoin('Mia Chen');
      s.mockCollaboration.simulateJoin('Ben Okafor');
      s.mockCollaboration.simulateHolder(mia);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(tester.widget<Switch>(find.byKey(_switch)).value, isTrue);
      await _finish(tester);
    });

    testWidgets('one person has none of it', (tester) async {
      final s = await pumpCollabPage(tester);
      expect(find.byKey(_button), findsNothing);
      expect(find.byKey(_switch), findsNothing);
      // Even if the person at the computer moves to another display.
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 1));
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      expect(find.textContaining('Following'), findsNothing);
      await _finish(tester);
    });
  });

  group('following to another display', () {
    testWidgets('goes where the operator is once they stayed there, and says so', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      expect(s.activeDisplayId, 1);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      // Not at once: the cursor may only be passing over.
      await _wait(tester, 350);
      expect(s.activeDisplayId, 1);
      await _wait(tester, 100);
      expect(s.activeDisplayId, 2);
      expect(find.text('Following Mia Chen to display 2'), findsOneWidget);
      // The note of an ordinary switch is not said on top of it.
      expect(find.textContaining('Now showing'), findsNothing);
      await _finish(tester);
    });

    testWidgets('does not go for a cursor that only passes over another display', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 300);
      s.mockCollaboration.simulateHolderPosition(_at(1));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      expect(find.textContaining('Following Mia Chen to'), findsNothing);
      // Moving about on the other display starts the wait only once.
      s.mockCollaboration.simulateHolderPosition(_at(2, 0.2));
      await settle(tester);
      await _wait(tester, 250);
      s.mockCollaboration.simulateHolderPosition(_at(2, 0.6));
      await settle(tester);
      await _wait(tester, 250);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('is there from the start when the operator is already on another display', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      expect(find.text('Following Mia Chen to display 2'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('goes after whoever operates next', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      s.mockCollaboration
        ..simulateHolder(ids[1])
        ..simulateHolderPosition(_at(1));
      await settle(tester);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 1);
      expect(find.text('Following Ben Okafor to display 1'), findsOneWidget);
      // The newer word replaces the older.
      expect(find.text('Following Mia Chen to display 2'), findsNothing);
      await _finish(tester);
    });

    testWidgets('follows the person at the computer too, by the name of the computer', (
      tester,
    ) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      expect(find.text('Following This computer to display 2'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('says it in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      await _wait(tester, 500);
      expect(find.text('跟随 Mia Chen 到显示器 2'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('only while this viewer does not operate', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(s.selfId)
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      // Taking over from the other one stops it, too.
      s.mockCollaboration.simulateHolder(ids[0]);
      await settle(tester);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      s.mockCollaboration
        ..simulateHolder(s.selfId)
        ..simulateHolderPosition(_at(1));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('and not while nobody operates', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateHolder(null);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      await _finish(tester);
    });

    testWidgets('not when the viewer switched it off, and again when it is back on', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      // Nothing paused is offered while it is off.
      expect(find.byKey(_pill), findsNothing);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('not for the picture of all displays side by side', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      await SessionDisplayViews.of(s)!.setTiled(true);
      await settle(tester);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 800);
      expect(find.textContaining('Following Mia Chen to'), findsNothing);
      expect(s.subscribedDisplayIds.length, greaterThan(1));
      await SessionDisplayViews.of(s)!.setTiled(false);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('not in a window that is for one display', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s, displayId: 1),
        controls: FakeWindowControls(),
        size: const Size(1100, 720),
      );
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('the picture comes in with a fade, unless the system asks for no motion', (
      tester,
    ) async {
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byType(RemoteVideoView),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;

      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      expect(opacity(), 1);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 400);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 80));
      expect(opacity(), allOf(greaterThan(0), lessThan(1)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(opacity(), 1);
      await _finish(tester);
    });

    testWidgets('with reduced motion the picture is simply there', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 400);
      expect(s.activeDisplayId, 2);
      final fade = tester.widget<FadeTransition>(
        find
            .descendant(of: find.byType(RemoteVideoView), matching: find.byType(FadeTransition))
            .first,
      );
      expect(fade.opacity.value, 1);
      await _finish(tester);
    });
  });

  group('choosing another display oneself', () {
    testWidgets('pauses following, says so, and offers to resume from a pill and the row', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      expect(find.byKey(_pill), findsNothing);

      await _chooseDisplay(tester, 1);
      expect(s.activeDisplayId, 1);
      expect(_follow(s).paused, isTrue);
      // Mia is on display 2, which is not what is shown: resuming has a point.
      expect(find.byKey(_pill), findsOneWidget);
      expect(find.text('Paused following Mia Chen'), findsOneWidget);
      expect(find.text('Resume following'), findsOneWidget);

      // And it stays where the viewer put it, however the operator moves.
      s.mockCollaboration.simulateHolderPosition(_at(2, 0.3));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);

      await _openPanel(tester);
      expect(_status(tester), 'Paused because you moved the view yourself');
      expect(find.byKey(_rowResume), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('resumes from the pill at once, without waiting', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      expect(find.byKey(_pill), findsOneWidget);

      await tester.tap(find.byKey(_pillResume));
      await tester.pump();
      await tester.pump();
      expect(_follow(s).paused, isFalse);
      expect(s.activeDisplayId, 2);
      expect(find.text('Following Mia Chen to display 2'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('resumes from the row of the roster', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      await _openPanel(tester);
      await tester.tap(find.byKey(_rowResume));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
      expect(_status(tester), 'Following Mia Chen');
      expect(find.byKey(_rowResume), findsNothing);
      await _finish(tester);
    });

    testWidgets('resumes when the switch is turned off and on', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      await _openPanel(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(find.byKey(_pill), findsNothing);
      expect(_follow(s).paused, isFalse);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('offers nothing when the operator is on the display that is shown', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      // The viewer chose the display they were on, or one the operator is on:
      // resuming would change nothing, so no pill; the row still says it.
      await _chooseDisplay(tester, 1);
      await _chooseDisplay(tester, 2);
      expect(s.activeDisplayId, 2);
      expect(_follow(s).paused, isTrue);
      expect(find.byKey(_pill), findsNothing);
      // Until the operator goes elsewhere.
      s.mockCollaboration.simulateHolderPosition(_at(1));
      await settle(tester);
      await _wait(tester, 800);
      expect(s.activeDisplayId, 2);
      expect(find.byKey(_pill), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('the pause ends when the viewer operates, or when nobody does', (tester) async {
      final (s, ids) = _group(2);
      final room = s.mockCollaboration;
      room
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      expect(_follow(s).paused, isTrue);

      room.simulateHolder(s.selfId);
      await settle(tester);
      expect(_follow(s).paused, isFalse);
      expect(_follow(s).mode, FollowMode.mine);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_pill), findsNothing);

      // Somebody else operates again: the picture goes to them, nothing is paused.
      room.simulateHolder(ids[1]);
      await settle(tester);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);

      await _chooseDisplay(tester, 1);
      expect(_follow(s).paused, isTrue);
      room.simulateHolder(null);
      await settle(tester);
      expect(_follow(s).paused, isFalse);
      expect(_follow(s).mode, FollowMode.idle);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('with following off nothing is paused and nothing is offered', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await s.sessionCollaboration.setFollowOperator(false);
      await settle(tester);
      await _chooseDisplay(tester, 1);
      expect(_follow(s).paused, isFalse);
      expect(find.byKey(_pill), findsNothing);
      await _openPanel(tester);
      expect(_status(tester), 'With this off, the view never switches by itself');
      await _finish(tester);
    });

    testWidgets('does not pause for the display that following itself went to', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(1));
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateHolderPosition(_at(2));
      await settle(tester);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      expect(_follow(s).paused, isFalse);
      s.mockCollaboration.simulateHolderPosition(_at(1));
      await settle(tester);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 1);
      expect(_follow(s).paused, isFalse);
      await _finish(tester);
    });

    testWidgets('the pill says it in Chinese, in the dark, above the notice of a blocked click', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(
        tester,
        session: s,
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      expect(find.text('已暂停跟随 Mia Chen'), findsOneWidget);
      expect(find.text('恢复跟随'), findsOneWidget);
      final alone = tester.getRect(find.byKey(_pill)).bottom;
      s.mockCollaboration.simulateBlocked(by: ids[0]);
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      final hint = tester.getRect(find.byKey(const ValueKey('collab-blocked-text')));
      final pill = tester.getRect(find.byKey(_pill));
      // It makes room: the two do not overlap.
      expect(pill.bottom, lessThanOrEqualTo(hint.top));
      expect(pill.bottom, lessThan(alone));
      await _finish(tester);
    });
  });

  group('the preference and the pause are the session\'s, not the page\'s', () {
    testWidgets('survive the page being built again', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration
        ..simulateHolder(ids[0])
        ..simulateHolderPosition(_at(2));
      await pumpCollabPage(tester, session: s);
      await _wait(tester, 500);
      await _chooseDisplay(tester, 1);
      expect(_follow(s).paused, isTrue);
      await tester.pumpWidget(const SizedBox());
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(1100, 720),
      );
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      expect(_follow(s).paused, isTrue);
      expect(find.byKey(_pill), findsOneWidget);
      await _finish(tester);
    });
  });
}

/// A computer that does not take a change of the preference.
class _FlakyFollow extends SpyCollaboration {
  _FlakyFollow() : super(viewerName: 'Sam Rivera', platform: CollaborationPlatform.macos);

  @override
  Future<void> setFollowOperator(bool enabled) => throw const KdError('network');
}
