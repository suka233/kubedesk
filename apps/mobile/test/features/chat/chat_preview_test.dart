import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/collab/collab_avatar.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_toolbar.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// Lets what just happened be built and run [millis]: an animation starts its clock at the
/// second frame after the change.
Future<void> later(WidgetTester tester, [int millis = 300]) async {
  await tester.pump();
  await tester.pump(ms(16));
  await tester.pump(ms(millis));
}

/// A session page over a room of [others] besides this phone. The group chat tells time by a
/// clock that the test moves, so that sending a few messages in a row is not "too fast".
class Page {
  Page(this.session);

  final CollabTestSession session;
  late final Map<String, int> ids;
}

Future<Page> openPage(
  WidgetTester tester, {
  int others = 2,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  bool groupChat = true,
  void Function(CollabTestSession s, Map<String, int> ids)? prepare,
}) async {
  skipSessionCoach();
  final prefs = MobilePrefs();
  await prefs.setTouchMode(TouchMode.touchpad);
  final session = CollabTestSession();
  final page = Page(session)..ids = fillRoom(session, others: others);
  if (!groupChat) session.mockGroupChat.simulateSupport(false);
  prepare?.call(session, page.ids);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: prefs,
    size: size,
    textScale: textScale,
    settings: settings,
  );
  return page;
}

Future<void> leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

Finder get preview => find.byKey(const ValueKey('chat-preview'));
Finder get badge => find.descendant(of: find.byType(SessionToolbar), matching: find.text('1'));

void main() {
  group('a new message while the chat is closed', () {
    testWidgets('shows who wrote it and what, at the top of the picture', (tester) async {
      final page = await openPage(tester);
      expect(preview, findsNothing);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'Can you look at this?');
      await later(tester);

      expect(preview, findsOneWidget);
      expect(find.descendant(of: preview, matching: find.text('Mira')), findsOneWidget);
      expect(
        find.descendant(of: preview, matching: find.text('Can you look at this?')),
        findsOneWidget,
      );
      // With a face in the colour of the writer.
      final face = tester.widget<ParticipantAvatar>(
        find.descendant(of: preview, matching: find.byType(ParticipantAvatar)),
      );
      expect(face.participant.displayName, 'Mira');
      // Under the bar of people and clear of the toolbar.
      expect(
        tester.getTopLeft(preview).dy,
        greaterThan(tester.getBottomLeft(find.byKey(const ValueKey('collab-pill'))).dy),
      );
      expect(
        tester.getBottomLeft(preview).dy,
        lessThan(tester.getTopLeft(find.byType(SessionToolbar)).dy),
      );
      // At least as high as a finger.
      expect(tester.getSize(preview).height, greaterThanOrEqualTo(44));
      await leave(tester);
    });

    testWidgets('shows only the latest, the count keeps adding up', (tester) async {
      final page = await openPage(tester);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'first');
      page.session.mockGroupChat.simulateMessage(page.ids['Jun']!, 'second');
      await later(tester);
      expect(find.descendant(of: preview, matching: find.text('second')), findsOneWidget);
      expect(find.text('first'), findsNothing);
      expect(find.descendant(of: preview, matching: find.text('Jun')), findsOneWidget);
      expect(
        find.descendant(of: find.byType(SessionToolbar), matching: find.text('2')),
        findsOneWidget,
      );
      await leave(tester);
    });

    testWidgets('goes after a few seconds and leaves the count', (tester) async {
      final page = await openPage(tester);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'hello');
      await tester.pump();
      await tester.pump(ms(6000));
      expect(preview, findsOneWidget);
      await tester.pump(ms(700));
      await tester.pump(ms(300));
      expect(preview, findsNothing);
      expect(badge, findsOneWidget);
      await leave(tester);
    });

    testWidgets('a tap opens the chat, which clears both', (tester) async {
      final page = await openPage(tester);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'open me');
      await later(tester);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.text('Group chat'), findsOneWidget);
      expect(find.text('open me'), findsOneWidget);
      expect(preview, findsNothing);
      expect(badge, findsNothing);
      await leave(tester);
    });

    testWidgets('does not appear for my own words, nor while the chat is open', (tester) async {
      final page = await openPage(tester);
      page.session.mockGroupChat.simulateMessage(page.session.meId, 'mine');
      await tester.pump();
      expect(preview, findsNothing);

      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'wait');
      await later(tester);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      page.session.mockGroupChat.simulateMessage(page.ids['Jun']!, 'while open');
      await tester.pumpAndSettle();
      expect(find.text('while open'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-preview')), findsNothing);
      await leave(tester);
    });

    testWidgets('takes no touches but its own: the picture below still gets them', (tester) async {
      final page = await openPage(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      page.session.mockGroupChat.simulateMessage(page.ids['Jun']!, 'a note over the picture');
      await later(tester);
      final box = tester.getRect(preview);
      expect(box.left, greaterThan(6));
      // A touch beside the note, at its height: it reaches the picture.
      final g = await tester.startGesture(Offset(4, box.center.dy));
      await tester.pump(ms(60));
      await g.up();
      await tester.pump();
      expect(page.session.debugInputLog.where((l) => l.startsWith('button')), [
        'button left down',
        'button left up',
      ]);
      await leave(tester);
    });

    testWidgets('is read out as it comes: the writer and the words', (tester) async {
      final handle = tester.ensureSemantics();
      final page = await openPage(tester);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'hello there');
      await later(tester);
      final node = tester.getSemantics(preview);
      expect(node.label, 'Mira: hello there');
      expect(node.flagsCollection.isLiveRegion, isTrue);
      expect(node.flagsCollection.isButton, isTrue);
      await tester.pump(ms(7000));
      handle.dispose();
      await leave(tester);
    });

    testWidgets('says it in Chinese', (tester) async {
      final page = await openPage(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, '你好');
      await later(tester);
      expect(find.descendant(of: preview, matching: find.text('你好')), findsOneWidget);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.text('群聊'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('cuts a long name and a long text, even on a small phone with large text', (
      tester,
    ) async {
      final page = await openPage(tester, size: kSmallPhone, textScale: 1.3);
      final long = page.session.room.simulateJoin(
        'A device with a name that is far too long to ever fit on one line',
      );
      page.session.mockGroupChat.simulateMessage(
        long,
        'A message that goes on and on and on, with more words than there is room for, '
        'so that it needs to be cut after the second line and not any later than that.',
      );
      await later(tester);
      expect(tester.takeException(), isNull);
      expect(preview, findsOneWidget);
      expect(tester.getSize(preview).width, lessThanOrEqualTo(320));
      await tester.pump(ms(7000));
      await leave(tester);
    });

    testWidgets('with two people it names the computer and has no face', (tester) async {
      final page = await openPage(tester, others: 0);
      page.session.mockGroupChat.simulateMessage(0, 'Back in five');
      await later(tester);
      expect(find.descendant(of: preview, matching: find.text('Office PC')), findsOneWidget);
      expect(find.descendant(of: preview, matching: find.byType(ParticipantAvatar)), findsNothing);
      expect(find.descendant(of: preview, matching: find.text('Back in five')), findsOneWidget);
      await tester.pump(ms(7000));
      await leave(tester);
    });

    testWidgets('a computer without a group chat shows the same note for its own chat', (
      tester,
    ) async {
      final page = await openPage(tester, groupChat: false);
      page.session.chat.simulateRemote('on the old channel');
      await later(tester);
      expect(find.descendant(of: preview, matching: find.text('Office PC')), findsOneWidget);
      expect(
        find.descendant(of: preview, matching: find.text('on the old channel')),
        findsOneWidget,
      );
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.text('Chat · Office PC'), findsOneWidget);
      await leave(tester);
    });
  });

  group('the unread count on the toolbar', () {
    testWidgets('counts the others, is read out in words, and goes when the chat is open', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final page = await openPage(tester);
      expect(badge, findsNothing);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'one');
      page.session.mockGroupChat.simulateMessage(page.session.meId, 'mine does not count');
      await later(tester);
      expect(badge, findsOneWidget);
      expect(find.bySemanticsLabel('More. 1 unread message'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      // The row of the chat in the list of options carries the number too.
      await tester.scrollUntilVisible(
        find.text('Chat'),
        200,
        scrollable: find
            .descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable))
            .first,
      );
      expect(find.text('Chat'), findsOneWidget);
      // The number is on its row as well.
      expect(find.text('1'), findsWidgets);
      await tester.tap(find.text('Chat'));
      await tester.pumpAndSettle();
      expect(find.text('Group chat'), findsOneWidget);
      expect(badge, findsNothing);
      handle.dispose();
      await leave(tester);
    });

    testWidgets('with large text on a small phone the toolbar still fits', (tester) async {
      final page = await openPage(tester, size: kSmallPhone, textScale: 1.3);
      page.session.mockGroupChat.simulateMessage(page.ids['Mira']!, 'hello');
      await later(tester);
      expect(tester.takeException(), isNull);
      expect(badge, findsOneWidget);
      await tester.pump(ms(7000));
      await leave(tester);
    });
  });
}
