import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/chat/chat_sheet.dart';
import 'package:kubedesk_mobile/features/collab/collab_avatar.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// A session on whose computer [others] controllers are connected besides this phone. The
/// group chat tells time by [clock], which a test moves.
class Room {
  Room({int others = 2}) {
    session = CollabTestSession(chatNow: () => _base.add(elapsed));
    ids = fillRoom(session, others: others);
  }

  final DateTime _base = DateTime.now();
  Duration elapsed = Duration.zero;
  late final CollabTestSession session;
  late final Map<String, int> ids;

  /// Moves the clock of the group chat on.
  void wait(Duration by) => elapsed += by;

  MockGroupChatView get chat => MockGroupChatView(session);
}

/// Shorthand over the scripted room of a session.
class MockGroupChatView {
  MockGroupChatView(this.session);

  final CollabTestSession session;

  void say(int id, String text) => session.mockGroupChat.simulateMessage(id, text);
  List<GroupChatMessage> get messages => session.mockGroupChat.messages;
}

Future<void> openSheet(
  WidgetTester tester,
  RemoteSession session, {
  ChatUnread? unread,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) async {
  await pumpMobileApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => showChatSheet(context, session, unread: unread),
            child: const Text('open chat'),
          ),
        ),
      ),
    ),
    size: size,
    textScale: textScale,
    settings: settings,
  );
  await tester.tap(find.text('open chat'));
  await tester.pumpAndSettle();
}

Finder avatarOf(String name) => find.byWidgetPredicate(
  (w) => w is ParticipantAvatar && w.participant.displayName == name,
);

Finder get anyAvatar => find.byType(ParticipantAvatar);

/// The bubble (the material the text lies on) of the message [text].
Finder bubble(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(Material)).first;

Future<void> typeAndSend(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
  await tester.tap(find.byTooltip('Send'));
  await tester.pumpAndSettle();
}

const _limitedText = 'Sending too fast. Try again in a moment.';

void main() {
  group('two people', () {
    testWidgets('look as the chat always did: no names, no faces, no group title', (tester) async {
      final room = Room(others: 0);
      await openSheet(tester, room.session);
      room.chat.say(0, 'Lunch at 12?');
      await typeAndSend(tester, 'Sure');
      await tester.pumpAndSettle();

      expect(find.text('Chat · Office PC'), findsOneWidget);
      expect(find.text('Group chat'), findsNothing);
      expect(anyAvatar, findsNothing);
      expect(find.text('This computer'), findsNothing);
      expect(find.byKey(const ValueKey('chat-before-join')), findsNothing);
      // The old places: theirs on the left, mine on the right.
      expect(tester.getTopLeft(find.text('Lunch at 12?')).dx, lessThan(60));
      expect(tester.getTopRight(find.text('Sure')).dx, greaterThan(330));
      // The words went through the group of the computer, which this phone has joined.
      expect(room.chat.messages.map((m) => m.text), ['Lunch at 12?', 'Sure']);
      expect(room.session.chat.messages, isEmpty);
    });

    testWidgets('the empty chat says what it always said', (tester) async {
      final room = Room(others: 0);
      await openSheet(tester, room.session);
      expect(find.text('No messages yet'), findsOneWidget);
      expect(
        find.text('Messages sent here are only seen by the other side of this session.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat-before-join')), findsNothing);
    });
  });

  group('a computer without a group chat', () {
    testWidgets('keeps the chat of the session, even with several people on it', (tester) async {
      final room = Room();
      room.session.mockGroupChat.simulateSupport(false);
      await openSheet(tester, room.session);
      room.session.chat.simulateRemote('from the session chat');
      await typeAndSend(tester, 'my answer');

      expect(find.text('Chat · Office PC'), findsOneWidget);
      expect(find.text('Group chat'), findsNothing);
      expect(anyAvatar, findsNothing);
      expect(find.text('from the session chat'), findsOneWidget);
      expect(room.session.chat.messages.map((m) => m.text), ['from the session chat', 'my answer']);
      expect(room.chat.messages, isEmpty);
    });

    testWidgets('and so does a phone that has not joined the group', (tester) async {
      final room = Room();
      room.session.mockGroupChat.simulatePermission(false);
      await openSheet(tester, room.session);
      await typeAndSend(tester, 'still works');
      expect(room.session.chat.messages.single.text, 'still works');
      expect(find.text('Group chat'), findsNothing);
    });

    testWidgets('moves to the group when it is joined later', (tester) async {
      final room = Room();
      room.session.mockGroupChat.simulatePermission(false);
      await openSheet(tester, room.session);
      expect(find.text('Chat · Office PC'), findsOneWidget);
      room.session.mockGroupChat.simulatePermission(true);
      await tester.pumpAndSettle();
      expect(find.text('Group chat'), findsOneWidget);
      room.chat.say(room.ids['Mira']!, 'now in the group');
      await tester.pumpAndSettle();
      expect(find.text('now in the group'), findsOneWidget);
    });
  });

  group('several people', () {
    testWidgets('the title says group chat and how many are in it', (tester) async {
      final room = Room();
      await openSheet(tester, room.session);
      expect(find.text('Group chat'), findsOneWidget);
      expect(find.text('3 people'), findsOneWidget);
      expect(find.text('Chat · Office PC'), findsNothing);
      // The title is whole, however little room it has (the test font is wide).
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('chat-group-title')), findsOneWidget);
    });

    testWidgets(
      'the faces of the people are by the title where there is room, and fewer where not',
      (
        tester,
      ) async {
        final room = Room(others: 6);
        await openSheet(tester, room.session, size: kPhoneLandscape);
        // Four faces and the number of the rest.
        expect(anyAvatar, findsNWidgets(4));
        expect(find.text('+3'), findsOneWidget);
        expect(find.text('7 people'), findsOneWidget);
      },
    );

    testWidgets('the title is in Chinese too, and the person at the computer is not counted', (
      tester,
    ) async {
      final room = Room();
      await openSheet(
        tester,
        room.session,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('群聊'), findsOneWidget);
      expect(find.text('3 人'), findsOneWidget);
      expect(find.text('你加入之前的消息不会显示'), findsOneWidget);
      expect(find.text('还没有消息'), findsOneWidget);
      expect(find.text('这里的消息会发给所有连着这台电脑的人'), findsOneWidget);
    });

    testWidgets('says that what was said before joining is not there, also with no messages', (
      tester,
    ) async {
      final room = Room();
      await openSheet(tester, room.session);
      expect(find.text('No messages yet'), findsOneWidget);
      expect(find.text('Messages here go to everyone connected to this computer'), findsOneWidget);
      expect(find.text('Messages from before you joined are not shown'), findsOneWidget);

      room.chat.say(room.ids['Mira']!, 'hello all');
      await tester.pumpAndSettle();
      expect(find.text('No messages yet'), findsNothing);
      // Still there, at the old end of the list.
      expect(find.text('Messages from before you joined are not shown'), findsOneWidget);
      final note = tester.getCenter(find.text('Messages from before you joined are not shown'));
      expect(note.dy, lessThan(tester.getCenter(find.text('hello all')).dy));
    });

    testWidgets('puts the name and the colour avatar of the writer on their message', (
      tester,
    ) async {
      final room = Room();
      await openSheet(tester, room.session);
      room.chat.say(room.ids['Mira']!, 'hello all');
      await tester.pumpAndSettle();

      expect(find.text('Mira'), findsOneWidget);
      // One face by the title and one by the message.
      final face = tester.widget<ParticipantAvatar>(
        find.descendant(
          of: find.byType(ListView),
          matching: avatarOf('Mira'),
        ),
      );
      expect(face.size, 28);
      expect(
        face.participant.colorIndex,
        room.session.room.state.participants.firstWhere((p) => p.displayName == 'Mira').colorIndex,
      );
      // The face is level with the top of the bubble, the name above both.
      final faceTop = tester
          .getTopLeft(find.descendant(of: find.byType(ListView), matching: avatarOf('Mira')))
          .dy;
      expect(faceTop, tester.getTopLeft(bubble('hello all')).dy);
      expect(tester.getBottomLeft(find.text('Mira')).dy, lessThanOrEqualTo(faceTop));
    });

    testWidgets('a run of messages of one person has one name, one face, one time', (tester) async {
      final room = Room();
      await openSheet(tester, room.session);
      final mira = room.ids['Mira']!;
      final jun = room.ids['Jun']!;
      for (final (id, text) in [
        (mira, 'a1'),
        (mira, 'a2'),
        (mira, 'a3'),
        (jun, 'b1'),
        (mira, 'a4'),
      ]) {
        room.chat.say(id, text);
      }
      await tester.pumpAndSettle();

      final inList = find.byType(ListView);
      expect(find.descendant(of: inList, matching: find.text('Mira')), findsNWidgets(2));
      expect(find.descendant(of: inList, matching: find.text('Jun')), findsOneWidget);
      expect(find.descendant(of: inList, matching: anyAvatar), findsNWidgets(3));
      // A time under the last message of each run.
      expect(find.textContaining(RegExp(r'^\d{2}:\d{2}$')), findsNWidgets(3));
      // The bubbles of a run line up under the first one, face or no face.
      final left = tester.getTopLeft(bubble('a1')).dx;
      expect(tester.getTopLeft(bubble('a2')).dx, left);
      expect(tester.getTopLeft(bubble('a3')).dx, left);
      expect(left, greaterThan(tester.getTopLeft(avatarOf('Mira').last).dx + 28));
      // The bubbles keep a plain colour; they are not dyed with the colour of the writer.
      final material = tester.widget<Material>(bubble('a1'));
      expect(material.color, isNot(isNull));
    });

    testWidgets('a pause of three minutes, or somebody else, starts a new run', (tester) async {
      final room = Room();
      await openSheet(tester, room.session);
      final mira = room.ids['Mira']!;
      room.chat.say(mira, 'early');
      room.wait(const Duration(minutes: 2, seconds: 30));
      room.chat.say(mira, 'still the same run');
      room.wait(const Duration(minutes: 3, seconds: 10));
      room.chat.say(mira, 'late');
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(ListView), matching: find.text('Mira')),
        findsNWidgets(2),
      );
      expect(
        tester.getTopLeft(bubble('early')).dx,
        tester.getTopLeft(bubble('still the same run')).dx,
      );
    });

    testWidgets('my own messages are on the right, with no name and no face', (tester) async {
      final room = Room();
      await openSheet(tester, room.session);
      await typeAndSend(tester, 'my words');
      expect(find.text('my words'), findsOneWidget);
      expect(tester.getTopRight(find.text('my words')).dx, greaterThan(330));
      expect(find.text('Sam'), findsNothing);
      expect(find.descendant(of: find.byType(ListView), matching: anyAvatar), findsNothing);
      expect(room.chat.messages.single.sender.displayName, 'Sam');
    });

    testWidgets('the person at the computer has the computer face and the "This computer" tag', (
      tester,
    ) async {
      final room = Room();
      await openSheet(tester, room.session);
      room.chat.say(0, 'Hi, I am at the desk');
      await tester.pumpAndSettle();

      expect(find.text('This computer'), findsOneWidget);
      final face = tester.widget<ParticipantAvatar>(
        find.descendant(of: find.byType(ListView), matching: anyAvatar),
      );
      expect(face.participant.kind, CollaborationParticipantKind.local);
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.byIcon(Icons.desktop_windows_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('an agent is told by a tag', (tester) async {
      final room = Room();
      final bot = room.session.room.simulateJoin(
        'Helper',
        kind: CollaborationParticipantKind.agent,
      );
      await openSheet(tester, room.session);
      room.chat.say(bot, 'I can help');
      await tester.pumpAndSettle();
      expect(find.text('Helper'), findsOneWidget);
      expect(find.text('Agent'), findsOneWidget);
      expect(find.text('4 people'), findsOneWidget);
    });

    testWidgets('the tag is in Chinese', (tester) async {
      final room = Room();
      final bot = room.session.room.simulateJoin(
        'Helper',
        kind: CollaborationParticipantKind.agent,
      );
      await openSheet(
        tester,
        room.session,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      room.chat.say(bot, 'ok');
      room.chat.say(0, 'at the desk');
      await tester.pumpAndSettle();
      expect(find.text('智能体'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
    });

    testWidgets('a long name is cut, not overflowing', (tester) async {
      final room = Room(others: 1);
      final long = room.session.room.simulateJoin(
        'A very long name of a device that nobody would ever want to type in full',
      );
      await openSheet(tester, room.session, size: kSmallPhone, textScale: 1.3);
      room.chat.say(long, 'hi there');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('hi there'), findsOneWidget);
    });

    testWidgets('screen readers hear who said what', (tester) async {
      final handle = tester.ensureSemantics();
      final room = Room();
      await openSheet(tester, room.session);
      room.chat.say(room.ids['Mira']!, 'hello all');
      await typeAndSend(tester, 'hello Mira');
      expect(find.bySemanticsLabel('Mira said: hello all'), findsOneWidget);
      expect(find.bySemanticsLabel('You: hello Mira'), findsOneWidget);
      expect(find.bySemanticsLabel('Group chat, 3 people'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('follows the number of people: the look comes and goes, the messages stay', (
      tester,
    ) async {
      final room = Room(others: 0);
      await openSheet(tester, room.session);
      room.chat.say(0, 'from the desk');
      await tester.pumpAndSettle();
      expect(find.text('Chat · Office PC'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-before-join')), findsNothing);

      final mira = room.session.room.simulateJoin('Mira');
      await tester.pumpAndSettle();
      expect(find.text('Group chat'), findsOneWidget);
      expect(find.text('2 people'), findsOneWidget);
      expect(find.text('from the desk'), findsOneWidget);
      expect(find.text('This computer'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-before-join')), findsOneWidget);

      room.session.room.simulateLeave(mira);
      await tester.pumpAndSettle();
      expect(find.text('Chat · Office PC'), findsOneWidget);
      expect(find.text('from the desk'), findsOneWidget);
      expect(find.text('This computer'), findsNothing);
    });

    testWidgets('fits a small phone with large text, and a phone on its side', (tester) async {
      final room = Room(others: 4);
      for (final id in room.ids.values) {
        room.chat.say(id, 'A fairly long message that has to wrap over several lines here.');
      }
      room.chat.say(0, '这是一条很长的中文消息，需要在窄屏上正确换行，不能溢出。');
      await openSheet(tester, room.session, size: kSmallPhone, textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(find.text('Group chat'), findsOneWidget);
    });

    testWidgets('keeps its composer with the keyboard up in landscape', (tester) async {
      final room = Room();
      await openSheet(tester, room.session, size: kPhoneLandscape);
      tester.view.viewInsets = const FakeViewPadding(bottom: 660);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(find.text('Messages from before you joined are not shown'), findsOneWidget);
    });
  });

  group('sending too fast', () {
    Future<void> sendFive(WidgetTester tester) async {
      for (var i = 1; i <= 5; i++) {
        await typeAndSend(tester, 'm$i');
      }
    }

    testWidgets('a sixth message in a second is held back with a light note, and its words stay', (
      tester,
    ) async {
      final room = Room();
      await openSheet(tester, room.session);
      await sendFive(tester);
      expect(find.text(_limitedText), findsNothing);

      // Not settled: how long the note stays is what is measured.
      await tester.enterText(find.byType(TextField), 'sixth');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      await tester.pump(ms(100));
      expect(find.text(_limitedText), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'sixth');
      // Not sent, and not the red failure.
      expect(find.text('sixth').evaluate().length, 1, reason: 'only in the field');
      expect(find.text('The message was not sent. Try again.'), findsNothing);
      expect(room.chat.messages.map((m) => m.text), ['m1', 'm2', 'm3', 'm4', 'm5']);

      // It goes by itself after three seconds.
      await tester.pump(ms(2700));
      expect(find.text(_limitedText), findsOneWidget);
      await tester.pump(ms(300));
      await tester.pumpAndSettle();
      expect(find.text(_limitedText), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'sixth');
    });

    testWidgets('sending again clears the note, and sends once the second has passed', (
      tester,
    ) async {
      final room = Room();
      await openSheet(tester, room.session);
      await sendFive(tester);
      await typeAndSend(tester, 'sixth');
      expect(find.text(_limitedText), findsOneWidget);

      room.wait(const Duration(seconds: 2));
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.text(_limitedText), findsNothing);
      expect(room.chat.messages.last.text, 'sixth');
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    });

    testWidgets('is read out as it appears, and is not an error', (tester) async {
      final handle = tester.ensureSemantics();
      final room = Room();
      await openSheet(tester, room.session);
      await sendFive(tester);
      await typeAndSend(tester, 'sixth');

      final note = find.byKey(const ValueKey('chat-rate-limited'));
      expect(note, findsOneWidget);
      final semantics = tester.getSemantics(
        find.ancestor(of: note, matching: find.byType(Semantics)).first,
      );
      expect(semantics.label, _limitedText);
      expect(semantics.flagsCollection.isLiveRegion, isTrue);
      await tester.pump(const Duration(seconds: 4));
      handle.dispose();
    });

    testWidgets('says it in Chinese', (tester) async {
      final room = Room();
      await openSheet(
        tester,
        room.session,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      for (var i = 1; i <= 5; i++) {
        await tester.enterText(find.byType(TextField), 'm$i');
        await tester.pump();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField), 'sixth');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.text('发送太快了，请稍后再发'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('another failure is still the red message', (tester) async {
      final room = Room();
      room.session.chatAccepts = false;
      await openSheet(tester, room.session);
      await typeAndSend(tester, 'nobody hears this');
      expect(find.text('The message was not sent. Try again.'), findsOneWidget);
      expect(find.text(_limitedText), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'nobody hears this',
      );
    });
  });

  group('unread', () {
    testWidgets('counts what others say, not what I say, until the chat is opened', (tester) async {
      final room = Room();
      final unread = ChatUnread.session(room.session);
      room.chat.say(room.ids['Mira']!, 'one');
      room.chat.say(0, 'two');
      room.chat.say(room.session.meId, 'mine');
      await tester.pump();
      expect(unread.unread, 2);

      await openSheet(tester, room.session, unread: unread);
      expect(unread.unread, 0);
      expect(find.text('one'), findsOneWidget);
      unread.dispose();
    });

    testWidgets('what comes while the chat is open is read, and counting starts again after', (
      tester,
    ) async {
      final room = Room();
      final unread = ChatUnread.session(room.session);
      await openSheet(tester, room.session, unread: unread);
      room.chat.say(room.ids['Jun']!, 'while open');
      await tester.pumpAndSettle();
      expect(find.text('while open'), findsOneWidget);
      expect(unread.unread, 0);
      expect(unread.preview, isNull);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      room.chat.say(room.ids['Jun']!, 'after');
      await tester.pump();
      expect(unread.unread, 1);
      unread.dispose();
    });

    testWidgets('counts the chat of the session until the group is joined, then the group', (
      tester,
    ) async {
      final room = Room();
      room.session.mockGroupChat.simulatePermission(false);
      final unread = ChatUnread.session(room.session);
      room.session.chat.simulateRemote('old channel');
      await tester.pump();
      expect(unread.unread, 1);

      room.session.mockGroupChat.simulatePermission(true);
      await tester.pump();
      room.chat.say(room.ids['Mira']!, 'new channel');
      await tester.pump();
      expect(unread.unread, 2);
      unread.dispose();
    });

    testWidgets('keeps counting past what the list of the group keeps', (tester) async {
      final room = Room();
      room.chat.say(room.ids['Mira']!, 'before');
      final unread = ChatUnread.session(room.session);
      await tester.pump();
      // 128 messages fill the list; each one after that pushes one out and still counts.
      for (var i = 0; i < 140; i++) {
        room.wait(const Duration(seconds: 2));
        room.chat.say(room.ids['Mira']!, 'm$i');
      }
      await tester.pump();
      expect(room.chat.messages, hasLength(128));
      expect(unread.unread, 140);
      unread.dispose();
    });
  });
}
