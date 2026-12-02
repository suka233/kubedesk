import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/chat/chat_sheet.dart';

import '../../support/harness.dart';

/// A session of a computer that has no group chat: the chat is the one of the session alone.
MockRemoteSession newSession() => MockRemoteSession(
  options: const MockOptions.test(platform: DevicePlatform.android),
  sessionId: 'chat-1',
  peerId: 'office-pc',
  peerName: 'Office PC',
  peerPlatform: DevicePlatform.windows,
)..mockGroupChat.simulateSupport(false);

/// Chat whose messages and failures are scripted by the test.
class FakeChat implements Chat {
  FakeChat([List<ChatMessage>? initial]) : _messages = [...?initial];

  final List<ChatMessage> _messages;
  final StreamController<List<ChatMessage>> _changes = StreamController.broadcast();
  bool failSends = false;

  @override
  List<ChatMessage> get messages => List.unmodifiable(_messages);
  @override
  Stream<List<ChatMessage>> get changes => _changes.stream;

  @override
  Future<void> send(String text) async {
    if (failSends) throw const KdError(KdErrorCode.network);
    add(text, fromMe: true);
  }

  void add(String text, {required bool fromMe, DateTime? at}) {
    _messages.add(
      ChatMessage(id: 'm${_messages.length}', text: text, fromMe: fromMe, at: at ?? DateTime.now()),
    );
    _changes.add(messages);
  }
}

ChatMessage message(String text, {bool fromMe = false, DateTime? at}) =>
    ChatMessage(id: text, text: text, fromMe: fromMe, at: at ?? DateTime.now());

/// A page with a button that opens the chat sheet of [session].
Future<MockKubeDeskClient> pumpChat(
  WidgetTester tester,
  RemoteSession session, {
  ChatUnread? unread,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) async {
  final client = await pumpMobileApp(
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
  return client;
}

void main() {
  group('chat sheet', () {
    testWidgets('starts empty and sends with the button', (tester) async {
      final s = newSession();
      await pumpChat(tester, s);
      expect(find.text('Chat · Office PC'), findsOneWidget);
      expect(find.text('No messages yet'), findsOneWidget);
      // Nothing to send yet: the send button is disabled.
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'hello there');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      expect(s.chat.messages.single.text, 'hello there');
      expect(s.chat.messages.single.fromMe, isTrue);
      expect(find.text('No messages yet'), findsNothing);
      expect(find.text('hello there'), findsOneWidget);
      // The composer was cleared.
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
      await s.close();
    });

    testWidgets('Enter on the keyboard adds a line instead of sending', (tester) async {
      final s = newSession();
      await pumpChat(tester, s);
      await tester.enterText(find.byType(TextField), 'line one');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      await tester.pump();
      expect(s.chat.messages, isEmpty);
      await s.close();
    });

    testWidgets('mine sits on the right, theirs on the left', (tester) async {
      final s = newSession();
      await pumpChat(tester, s);
      s.chat.simulateRemote('from the other side');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'from me');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      final theirs = tester.getTopLeft(find.text('from the other side'));
      final mine = tester.getTopRight(find.text('from me'));
      expect(theirs.dx, lessThan(60));
      expect(mine.dx, greaterThan(330));
      expect(tester.getTopLeft(find.text('from me')).dy, greaterThan(theirs.dy));
      await s.close();
    });

    testWidgets('a failed send keeps the text and says so', (tester) async {
      final chat = FakeChat()..failSends = true;
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
      );
      await tester.enterText(find.byType(TextField), 'important');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      expect(find.text('The message was not sent. Try again.'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'important');

      chat.failSends = false;
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.text('The message was not sent. Try again.'), findsNothing);
      expect(chat.messages.single.text, 'important');
    });

    testWidgets('separates days and times', (tester) async {
      final now = DateTime.now();
      final chat = FakeChat([
        message('three days ago', at: now.subtract(const Duration(days: 3))),
        message('yesterday text', at: now.subtract(const Duration(days: 1))),
        message('today text', fromMe: true, at: now),
      ]);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
      );
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d{4}-\d{2}-\d{2}$')), findsOneWidget);
    });

    testWidgets('a new message while scrolled up shows a chip that jumps down', (tester) async {
      final chat = FakeChat([for (var i = 0; i < 40; i++) message('message $i', fromMe: i.isEven)]);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
      );
      expect(find.text('message 39'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('message 39'), findsNothing);

      chat.add('late news', fromMe: false);
      await tester.pumpAndSettle();
      expect(find.text('New messages'), findsOneWidget);

      await tester.tap(find.text('New messages'));
      await tester.pumpAndSettle();
      expect(find.text('New messages'), findsNothing);
      expect(find.text('late news'), findsOneWidget);
    });

    testWidgets('a message of mine scrolls to the bottom without a chip', (tester) async {
      final chat = FakeChat([for (var i = 0; i < 40; i++) message('message $i')]);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'my reply');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.text('New messages'), findsNothing);
      expect(find.text('my reply'), findsOneWidget);
    });

    testWidgets('long press copies the message', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final chat = FakeChat([message('copy me')]);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
      );
      await tester.longPress(find.text('copy me'));
      await tester.pump();
      expect(copied, 'copy me');
      expect(find.text('Copied'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Copied'), findsNothing);
    });

    testWidgets('texts follow the language setting', (tester) async {
      final s = newSession();
      await pumpChat(
        tester,
        s,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('聊天 · Office PC'), findsOneWidget);
      expect(find.text('还没有消息'), findsOneWidget);
      expect(find.text('输入消息…'), findsOneWidget);
      await s.close();
    });
  });

  group('ChatUnread', () {
    testWidgets('counts incoming messages and not my own', (tester) async {
      final s = newSession();
      s.chat.simulateRemote('before');
      final unread = ChatUnread(s.chat);
      var notified = 0;
      unread.addListener(() => notified++);
      // Messages that existed before count as seen.
      expect(unread.unread, 0);

      s.chat.simulateRemote('one');
      s.chat.simulateRemote('two');
      await s.chat.send('mine');
      await tester.pump();
      expect(unread.unread, 2);
      expect(notified, 2);

      unread.markRead();
      expect(unread.unread, 0);
      expect(notified, 3);
      unread.markRead();
      expect(notified, 3, reason: 'nothing changed');

      s.chat.simulateRemote('three');
      await tester.pump();
      expect(unread.unread, 1);
      unread.dispose();
      await s.close();
    });

    testWidgets('stops listening when disposed', (tester) async {
      final chat = FakeChat();
      final unread = ChatUnread(chat);
      var notified = 0;
      unread.addListener(() => notified++);
      chat.add('a', fromMe: false);
      await tester.pump();
      expect(notified, 1);
      unread.dispose();
      chat.add('b', fromMe: false);
      await tester.pump();
      expect(notified, 1);
    });

    testWidgets('does not count what arrives while the sheet is open', (tester) async {
      final s = newSession();
      final unread = ChatUnread(s.chat);
      await pumpChat(tester, s, unread: unread);

      s.chat.simulateRemote('while open');
      await tester.pumpAndSettle();
      expect(find.text('while open'), findsOneWidget);
      expect(unread.unread, 0);

      // Close the sheet; later messages count again.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      s.chat.simulateRemote('after close');
      await tester.pump();
      expect(unread.unread, 1);
      unread.dispose();
      await s.close();
    });

    testWidgets('opening the sheet marks the backlog read', (tester) async {
      final s = newSession();
      final unread = ChatUnread(s.chat);
      s.chat.simulateRemote('waiting');
      await tester.pump();
      expect(unread.unread, 1);

      await pumpChat(tester, s, unread: unread);
      expect(unread.unread, 0);
      expect(find.text('waiting'), findsOneWidget);
      unread.dispose();
      await s.close();
    });
  });

  group('fit', () {
    testWidgets('long messages on a 320 px phone at 1.3 text scale', (tester) async {
      final chat = FakeChat([
        message('A fairly long message that has to wrap over several lines on a narrow screen.'),
        message(
          'Another one that is mine and also long enough to wrap around the bubble edges nicely.',
          fromMe: true,
        ),
        message('超长的中文消息也需要在窄屏上正确换行，不能溢出气泡边缘，也不能被截断。'),
      ]);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: ChatView(chat: chat, peerName: 'Office PC'),
        ),
        size: kSmallPhone,
        textScale: 1.3,
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('fairly long'), findsOneWidget);
    });

    testWidgets('the sheet in landscape with the keyboard up keeps the composer', (tester) async {
      final s = newSession();
      await pumpChat(tester, s, size: kPhoneLandscape);
      // A landscape keyboard takes about 220 of the 390 logical pixels.
      tester.view.viewInsets = const FakeViewPadding(bottom: 660);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final field = tester.getRect(find.byType(TextField));
      expect(field.bottom, lessThanOrEqualTo(390 - 220 + 0.5));
      expect(field.top, greaterThanOrEqualTo(0));
      expect(find.byTooltip('Send'), findsOneWidget);
      await s.close();
    });

    testWidgets('the sheet itself at 320 px and 1.3 text scale', (tester) async {
      final s = newSession();
      s.chat.simulateRemote('hello from the other side');
      await pumpChat(tester, s, size: kSmallPhone, textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(find.text('Chat · Office PC'), findsOneWidget);
      await s.close();
    });
  });
}
