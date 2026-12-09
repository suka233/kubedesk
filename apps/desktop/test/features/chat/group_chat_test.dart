import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/chat/chat_feed.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_avatar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../collaboration/_collab_harness.dart';

final _field = find.byType(TextField);
final _send = find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded);
final _chatButton = find.byKey(const ValueKey('session-chat-button'));
final _preview = find.byKey(const ValueKey('session-chat-preview'));
final _title = find.byKey(const ValueKey('chat-group-title'));
final _beforeJoin = find.byKey(const ValueKey('chat-before-join'));

Finder _face(int id) => find.byKey(ValueKey('chat-face-$id'));
Finder _author(int id) => find.byKey(ValueKey('chat-author-$id'));

class _ChatSession extends CollabSession {
  _ChatSession(this._now);

  final DateTime Function() _now;

  late final _chat = MockGroupChat(
    () => mockCollaboration.state,
    granted: grantedPermissions.contains(SessionPermission.chat),
    now: _now,
  );

  @override
  MockGroupChat get mockGroupChat => _chat;
}

/// A session with [names] already in it (the viewer is the first person), its
/// chat open unless [chatOpen] is false, and the page drawn.
Future<(CollabSession, List<int>)> _open(
  WidgetTester tester, {
  List<String> names = const ['Mia Chen', '林悦'],
  bool chatOpen = true,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  Size size = const Size(1100, 720),
}) async {
  final s = _ChatSession(tester.binding.clock.now);
  final ids = [for (final name in names) s.mockCollaboration.simulateJoin(name)];
  SessionViewState.of(s).chatOpen = chatOpen;
  await pumpCollabPage(tester, session: s, locale: locale, brightness: brightness, size: size);
  return (s, ids);
}

/// Delivers what was said, and draws it.
Future<void> _said(WidgetTester tester) async {
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 50));
}

/// Lets previews, notes and timers of the page run out.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 40));
}

void main() {
  group('with several people it is a group', () {
    testWidgets('the title says how many, and the panel notes what it does not show', (
      tester,
    ) async {
      await _open(tester);
      expect(_title, findsOneWidget);
      expect(find.text('Group chat'), findsOneWidget);
      // The viewer and two more.
      expect(find.byKey(const ValueKey('chat-group-count')), findsOneWidget);
      expect(find.text('3 people'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-group-faces')), findsOneWidget);
      expect(_beforeJoin, findsOneWidget);
      expect(find.text('Messages from before you joined are not shown'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('what one person writes in a row is one group, with one face and one name', (
      tester,
    ) async {
      final (s, ids) = await _open(tester);
      final c = s.mockGroupChat;
      c.simulateMessage(ids[0], 'first');
      c.simulateMessage(ids[0], 'second');
      c.simulateMessage(ids[1], 'third');
      c.simulateMessage(ids[0], 'fourth');
      await _said(tester);
      for (final text in ['first', 'second', 'third', 'fourth']) {
        expect(find.text(text), findsOneWidget);
      }
      // Mia has two runs, 林悦 one.
      expect(_face(ids[0]), findsNWidgets(2));
      expect(_author(ids[0]), findsNWidgets(2));
      expect(_face(ids[1]), findsOneWidget);
      expect(_author(ids[1]), findsOneWidget);
      expect(find.descendant(of: _author(ids[1]), matching: find.text('林悦')), findsOneWidget);
      // The time stands under the last of a run only.
      expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsNWidgets(3));
      // The faces stand to the left of the words, in the column the face takes.
      expect(
        tester.getTopLeft(_face(ids[0]).first).dx,
        lessThan(tester.getTopLeft(find.text('first')).dx),
      );
      await _finish(tester);
    });

    testWidgets('the others are named under their face, the viewer is not named at all', (
      tester,
    ) async {
      final (s, ids) = await _open(tester);
      s.mockGroupChat.simulateMessage(ids[0], 'from Mia');
      await s.groupChat!.send('from me');
      await _said(tester);
      final name = tester.widget<Text>(
        find.descendant(of: _author(ids[0]), matching: find.text('Mia Chen')),
      );
      // Her face is orange, as Mia is everywhere else; the words are quiet.
      expect(name.style!.fontWeight, FontWeight.w600);
      final orange = find.descendant(
        of: _face(ids[0]),
        matching: find.byWidgetPredicate((w) {
          final decoration = w is Container ? w.decoration : null;
          return decoration is BoxDecoration && decoration.color == const Color(0xFFBA5209);
        }),
      );
      expect(orange, findsOneWidget);
      expect(find.text('from me'), findsOneWidget);
      expect(_face(s.selfId), findsNothing);
      expect(_author(s.selfId), findsNothing);
      // Mine on the right, theirs on the left.
      expect(
        tester.getCenter(find.text('from me')).dx,
        greaterThan(tester.getCenter(find.text('from Mia')).dx),
      );
      await _finish(tester);
    });

    testWidgets('the person at the computer is marked "This computer"', (tester) async {
      final (s, _) = await _open(tester);
      s.mockGroupChat.simulateMessage(0, 'I am here too');
      await _said(tester);
      expect(_face(0), findsOneWidget);
      expect(
        find.descendant(of: _face(0), matching: find.byIcon(Icons.computer_rounded)),
        findsOneWidget,
      );
      expect(find.descendant(of: _author(0), matching: find.text('This computer')), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('an agent is marked as one', (tester) async {
      final s = CollabSession();
      final agent = s.mockCollaboration.simulateJoin(
        'Helper',
        kind: CollaborationParticipantKind.agent,
      );
      s.mockCollaboration.simulateJoin('Mia Chen');
      SessionViewState.of(s).chatOpen = true;
      await pumpCollabPage(tester, session: s);
      s.mockGroupChat.simulateMessage(agent, 'Done');
      await _said(tester);
      expect(find.descendant(of: _author(agent), matching: find.text('Agent')), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('messages are read out with the name of whoever wrote them', (tester) async {
      final handle = tester.ensureSemantics();
      final (s, ids) = await _open(tester);
      s.mockGroupChat.simulateMessage(ids[0], 'Can you hear me?');
      await _said(tester);
      expect(find.bySemanticsLabel('Mia Chen: Can you hear me?'), findsOneWidget);
      await _finish(tester);
      handle.dispose();
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final (s, ids) = await _open(
        tester,
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      s.mockGroupChat.simulateMessage(ids[0], '你好');
      s.mockGroupChat.simulateMessage(0, '我也在');
      await _said(tester);
      expect(find.text('群聊'), findsWidgets);
      expect(find.text('3 人'), findsOneWidget);
      expect(find.text('你加入之前的消息不会显示'), findsOneWidget);
      expect(find.descendant(of: _author(0), matching: find.text('本机')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _finish(tester);
    });

    testWidgets('fits a narrow panel without overflowing', (tester) async {
      final (s, ids) = await _open(tester, size: const Size(700, 500));
      SessionViewState.of(s).chatWidth = SessionViewState.minPanelWidth;
      s.mockGroupChat.simulateMessage(ids[0], List.filled(30, 'wide').join(' '));
      s.mockGroupChat.simulateMessage(0, 'ok');
      await _said(tester);
      expect(tester.takeException(), isNull);
      await _finish(tester);
    });
  });

  group('between two it stays a conversation', () {
    testWidgets('no title, no faces, no names, no note about what came before', (tester) async {
      final (s, _) = await _open(tester, names: const []);
      s.mockGroupChat.simulateMessage(0, 'Hi, can you see my screen?');
      await s.groupChat!.send('Yes');
      await _said(tester);
      expect(_title, findsNothing);
      expect(_beforeJoin, findsNothing);
      expect(find.byKey(const ValueKey('chat-group-faces')), findsNothing);
      expect(_face(0), findsNothing);
      expect(_author(0), findsNothing);
      // The panel is called "Chat", as it always was.
      expect(find.text('Chat'), findsWidgets);
      expect(find.text('Group chat'), findsNothing);
      // The other side on the left, this viewer on the right.
      expect(
        tester.getCenter(find.text('Yes')).dx,
        greaterThan(tester.getCenter(find.text('Hi, can you see my screen?')).dx),
      );
      await _finish(tester);
    });

    testWidgets('it becomes a group when a second person comes, and goes back when they leave', (
      tester,
    ) async {
      final (s, _) = await _open(tester, names: const []);
      s.mockGroupChat.simulateMessage(0, 'Hello');
      await _said(tester);
      expect(_title, findsNothing);
      expect(_face(0), findsNothing);

      final mia = s.mockCollaboration.simulateJoin('Mia Chen');
      await _said(tester);
      expect(_title, findsOneWidget);
      expect(_beforeJoin, findsOneWidget);
      // What was already said is kept, and now says who said it.
      expect(find.text('Hello'), findsOneWidget);
      expect(_face(0), findsOneWidget);

      s.mockCollaboration.simulateLeave(mia);
      await _said(tester);
      expect(_title, findsNothing);
      expect(find.text('Hello'), findsOneWidget);
      expect(_face(0), findsNothing);
      await _finish(tester);
    });

    testWidgets('where the computer has no group chat the old chat is used, and looks the same', (
      tester,
    ) async {
      final s = CollabSession();
      s.mockCollaboration.simulateJoin('Mia Chen');
      s.mockGroupChat.simulateSupport(false);
      SessionViewState.of(s).chatOpen = true;
      await pumpCollabPage(tester, session: s);
      expect(SessionChatFeed.of(s).usesGroup, isFalse);
      s.simulateRemoteChat('hello from the other side');
      await _said(tester);
      expect(find.text('hello from the other side'), findsOneWidget);
      expect(_title, findsNothing);
      expect(_face(0), findsNothing);
      await s.chat.send('and back');
      await _said(tester);
      expect(find.text('and back'), findsOneWidget);
      await _finish(tester);
    });
  });

  group('writing too fast', () {
    Future<void> fill(CollabSession s) async {
      for (var i = 0; i < 5; i++) {
        await s.groupChat!.send('quick $i');
      }
    }

    testWidgets('a quiet note over the box, the words stay, and it goes by itself', (tester) async {
      final (s, _) = await _open(tester);
      await fill(s);
      await _said(tester);
      await tester.enterText(_field, 'one more');
      await tester.pump();
      await tester.tap(_send);
      await _said(tester);
      expect(find.byKey(const ValueKey('chat-rate-note')), findsOneWidget);
      expect(find.text('Sending too fast. Try again in a moment.'), findsOneWidget);
      // It is not the red failure, and the box still has what was written.
      expect(find.text('The message was not sent. Try again.'), findsNothing);
      expect(tester.widget<TextField>(_field).controller!.text, 'one more');
      expect(find.text('one more'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(find.byKey(const ValueKey('chat-rate-note')), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.byKey(const ValueKey('chat-rate-note')), findsNothing);
      expect(tester.widget<TextField>(_field).controller!.text, 'one more');
      await _finish(tester);
    });

    testWidgets('it is not a dialog, and it is announced', (tester) async {
      final handle = tester.ensureSemantics();
      final (s, _) = await _open(tester);
      await fill(s);
      await tester.enterText(_field, 'x');
      await tester.pump();
      await tester.tap(_send);
      await _said(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.bySemanticsLabel('Sending too fast. Try again in a moment.'), findsOneWidget);
      await _finish(tester);
      handle.dispose();
    });

    testWidgets('sending again takes the note away', (tester) async {
      final (s, _) = await _open(tester);
      await fill(s);
      await tester.enterText(_field, 'x');
      await tester.pump();
      await tester.tap(_send);
      await _said(tester);
      expect(find.byKey(const ValueKey('chat-rate-note')), findsOneWidget);
      // The second has passed: the box is open again and the same words go.
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.tap(_send);
      await _said(tester);
      expect(find.byKey(const ValueKey('chat-rate-note')), findsNothing);
      expect(find.text('x'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('reads in Chinese', (tester) async {
      final (s, _) = await _open(tester, locale: const Locale('zh'));
      await fill(s);
      await tester.enterText(_field, '再发一条');
      await tester.pump();
      await tester.tap(_send);
      await _said(tester);
      expect(find.text('发送太快了，请稍后再发'), findsOneWidget);
      await _finish(tester);
    });
  });

  group('while the chat is closed', () {
    testWidgets('the button counts what the others wrote, and opening it reads it', (tester) async {
      final (s, ids) = await _open(tester, chatOpen: false);
      expect(find.descendant(of: _chatButton, matching: find.byType(KdCountBadge)), findsNothing);
      s.mockGroupChat.simulateMessage(ids[0], 'one');
      s.mockGroupChat.simulateMessage(ids[1], 'two');
      await _said(tester);
      expect(
        find.descendant(of: _chatButton, matching: find.text('2')),
        findsOneWidget,
      );
      // What the viewer writes themselves is not news.
      await s.groupChat!.send('mine');
      await _said(tester);
      expect(SessionChatFeed.of(s).unread, 2);

      await tester.tap(_chatButton);
      await _said(tester);
      await _said(tester);
      expect(SessionChatFeed.of(s).unread, 0);
      expect(find.descendant(of: _chatButton, matching: find.byType(KdCountBadge)), findsNothing);
      expect(find.text('one'), findsOneWidget);
      expect(find.text('mine'), findsOneWidget);

      // Open, what comes is read at once.
      s.mockGroupChat.simulateMessage(ids[0], 'three');
      await _said(tester);
      expect(SessionChatFeed.of(s).unread, 0);
      await _finish(tester);
    });

    testWidgets('the button is the group one while several are in it', (tester) async {
      final (_, _) = await _open(tester, chatOpen: false);
      expect(
        find.descendant(of: _chatButton, matching: find.byIcon(Icons.forum_outlined)),
        findsOneWidget,
      );
      await _finish(tester);
    });

    testWidgets('a small preview names who wrote, and does not cover the picture', (tester) async {
      final (s, ids) = await _open(tester, chatOpen: false);
      s.mockGroupChat.simulateMessage(ids[0], 'Look at the left window');
      await _said(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_preview, findsOneWidget);
      expect(find.descendant(of: _preview, matching: find.text('Mia Chen')), findsOneWidget);
      expect(
        find.descendant(of: _preview, matching: find.text('Look at the left window')),
        findsOneWidget,
      );
      // Mia's face, in her colour.
      expect(
        find.descendant(of: _preview, matching: find.byType(ParticipantAvatar)),
        findsOneWidget,
      );
      // Small, at the corner.
      final box = tester.getRect(_preview);
      expect(box.width, lessThanOrEqualTo(320));
      expect(box.height, lessThan(120));

      // A newer message replaces it; the count is on the button.
      s.mockGroupChat.simulateMessage(ids[1], 'And this one');
      await _said(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.descendant(of: _preview, matching: find.text('林悦')), findsOneWidget);
      expect(find.descendant(of: _preview, matching: find.text('And this one')), findsOneWidget);
      expect(
        find.descendant(of: _preview, matching: find.text('Look at the left window')),
        findsNothing,
      );
      expect(find.descendant(of: _chatButton, matching: find.text('2')), findsOneWidget);

      // It goes by itself.
      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_preview, findsNothing);
      expect(SessionChatFeed.of(s).unread, 2);
      await _finish(tester);
    });

    testWidgets('a click on it opens the chat, which then shows the message', (tester) async {
      final (s, ids) = await _open(tester, chatOpen: false);
      s.mockGroupChat.simulateMessage(ids[0], 'Please look');
      await _said(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(_preview);
      await _said(tester);
      await _said(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_preview, findsNothing);
      expect(SessionViewState.of(s).chatOpen, isTrue);
      expect(find.text('Please look'), findsOneWidget);
      expect(_title, findsOneWidget);
      await _finish(tester);
    });

    testWidgets('nothing shows for what the viewer wrote, or while the chat is open', (
      tester,
    ) async {
      final (s, ids) = await _open(tester, chatOpen: false);
      await s.groupChat!.send('mine');
      await _said(tester);
      expect(_preview, findsNothing);
      SessionViewState.of(s).chatOpen = true;
      await _said(tester);
      s.mockGroupChat.simulateMessage(ids[0], 'while open');
      await _said(tester);
      expect(_preview, findsNothing);
      await _finish(tester);
    });

    testWidgets('between two it says the name of the computer, as it always did', (tester) async {
      final (s, _) = await _open(tester, names: const [], chatOpen: false);
      s.mockGroupChat.simulateMessage(0, 'Anything to add?');
      await _said(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Design Mac: Anything to add?'), findsOneWidget);
      await _finish(tester);
    });
  });

  group('the feed', () {
    testWidgets('keeps counting while no panel is open, and the panel reads it when it opens', (
      tester,
    ) async {
      final (s, ids) = await _open(tester, chatOpen: false);
      final feed = SessionChatFeed.of(s);
      s.mockGroupChat.simulateMessage(ids[0], 'a');
      s.mockGroupChat.simulateMessage(ids[0], 'b');
      s.mockGroupChat.simulateMessage(0, 'c');
      await _said(tester);
      expect(feed.unread, 3);
      expect(feed.latest!.text, 'c');
      expect(feed.entries.map((e) => e.text), ['a', 'b', 'c']);
      expect(feed.entries.map((e) => e.mine), [false, false, false]);
      expect(feed.members.map((p) => p.displayName), ['Sam Rivera', 'Mia Chen', '林悦']);
      expect(feed.grouped, isTrue);
      await _finish(tester);
    });

    testWidgets('a message that cannot be sent is an error for the panel to show', (tester) async {
      final (s, _) = await _open(tester);
      // Too many at once.
      for (var i = 0; i < 5; i++) {
        await SessionChatFeed.of(s).send('m$i');
      }
      await expectLater(
        SessionChatFeed.of(s).send('m5'),
        throwsA(predicate<Object>(isChatRateLimited)),
      );
      await _finish(tester);
    });
  });

  testWidgets('Enter sends in the group too, and Shift+Enter does not', (tester) async {
    final (s, _) = await _open(tester);
    await tester.tap(_field);
    await tester.enterText(_field, 'to all');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await _said(tester);
    expect(s.mockGroupChat.messages, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _said(tester);
    expect(s.mockGroupChat.messages.map((m) => m.text), ['to all']);
    expect(find.text('to all'), findsOneWidget);
    await _finish(tester);
  });
}
