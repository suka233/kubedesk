import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/collab/collab_pill.dart';
import 'package:kubedesk_mobile/features/collab/follow_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/voice_follow_support.dart';

/// The smallest phone the app runs on, with the largest text the system offers. The test font
/// is wider than any real one, so what fits here fits on the phone.
const _smallest = Size(320, 568);
const _largest = 2.0;

CollaborationPoint _at(int display) => CollaborationPoint(displayId: display, x: 0.5, y: 0.5);

/// Every [Text] under [finder] is drawn whole: none of it was cut by a line limit.
void _expectWhole(WidgetTester tester, Finder finder, {required String what}) {
  expect(finder, findsWidgets, reason: what);
  for (final element in finder.evaluate()) {
    final paragraphs = find.descendant(
      of: find.byElementPredicate((e) => e == element),
      matching: find.byType(RichText),
    );
    final targets = paragraphs.evaluate().isEmpty ? [element] : paragraphs.evaluate().toList();
    for (final target in targets) {
      final render = target.renderObject;
      if (render is RenderParagraph) {
        expect(
          render.didExceedMaxLines,
          isFalse,
          reason: '$what is cut: ${render.text.toPlainText()}',
        );
      }
    }
  }
}

Future<SessionEnv> _open(
  WidgetTester tester, {
  void Function(SpySession s, Map<String, int> ids)? prepare,
}) => openGroup(
  tester,
  size: _smallest,
  textScale: _largest,
  others: 3,
  prepare: (s, ids) {
    s.room
      ..simulateVoiceJoin(ids['Mira']!)
      ..simulateVoiceJoin(ids['Jun']!)
      ..simulateVoiceJoin(ids['Dev laptop']!);
    prepare?.call(s, ids);
  },
);

void main() {
  setUp(resetSessionCoach);

  group('the smallest screen with the largest text', () {
    testWidgets('has the whole offer to join: the words, the number of people, the button', (
      tester,
    ) async {
      await _open(tester);
      expect(tester.takeException(), isNull);
      _expectWhole(tester, find.byKey(const ValueKey('voice-join-count')), what: 'the count');
      _expectWhole(tester, find.text('Voice in progress'), what: 'the title of the offer');
      _expectWhole(tester, find.text('Join voice'), what: 'the button of the offer');
      await leavePage(tester);
    });

    testWidgets('has the whole call: whom it is with, how long, how many, and the mute', (
      tester,
    ) async {
      final env = await _open(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      await tester.tap(find.byKey(const ValueKey('voice-join')));
      await later(tester, 300);
      env.room.simulateVoiceMute(env.meId, true, byHost: true);
      await later(tester, 400);
      expect(tester.takeException(), isNull);
      _expectWhole(tester, find.byKey(const ValueKey('voice-group-count')), what: 'the count');
      _expectWhole(tester, find.text('In a call with Office PC'), what: 'whom the call is with');
      _expectWhole(tester, find.text('You are muted'), what: 'the mute');
      _expectWhole(tester, find.text('This computer muted your microphone'), what: 'the notice');
      expect(find.text('4 people'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('has the name of whoever operates whole in the bar at the top', (tester) async {
      await _open(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Dev laptop']));
      expect(tester.takeException(), isNull);
      final status = find.descendant(
        of: find.byType(CollabPill),
        matching: find.text('Dev laptop is operating'),
      );
      _expectWhole(tester, status, what: 'who operates');
      await leavePage(tester);
    });

    testWidgets('has the capsule that offers to resume whole, on lines that fit', (tester) async {
      final env = await _open(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      await tester.tap(find.text('Display').first);
      await later(tester, 500);
      await tester.tap(find.textContaining('Display 2'));
      await later(tester, 500);
      await tester.tapAt(const Offset(160, 20));
      await later(tester, 500);
      env.room.simulateHolderPosition(_at(1));
      await later(tester, 500);
      final capsule = find.byType(FollowPausedPill);
      expect(capsule, findsOneWidget);
      expect(tester.takeException(), isNull);
      _expectWhole(tester, find.text('Paused following Mira'), what: 'the label of the capsule');
      // The button says what it does on one line (in short words where the full ones do not
      // fit), and the capsule stays inside the screen.
      final button = find.byKey(const ValueKey('follow-resume-pill'));
      _expectWhole(tester, button, what: 'the button of the capsule');
      final words = find.descendant(of: button, matching: find.byType(Text));
      expect(tester.getSize(words).height, lessThan(60));
      expect(find.text('Resume following'), findsNothing);
      expect(find.text('Resume'), findsOneWidget);
      expect(tester.getRect(capsule).right, lessThanOrEqualTo(_smallest.width));
      await leavePage(tester);
    });
  });
}
