import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/chat/chat_panel.dart';

import '../files/_harness.dart';

ChatMessage _msg(
  String id,
  String text, {
  bool mine = false,
  DateTime? at,
}) => ChatMessage(id: id, text: text, fromMe: mine, at: at ?? DateTime.now());

Future<FakeChat> _pump(
  WidgetTester tester, {
  List<ChatMessage> initial = const [],
  Size size = const Size(420, 640),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  final chat = FakeChat(initial);
  await tester.pumpWidget(
    harness(
      ChatPanel(chat: chat),
      brightness: brightness,
      locale: locale,
    ),
  );
  await settle(tester);
  return chat;
}

Finder get _field => find.byType(TextField);
Finder get _sendButton => find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded);

void main() {
  testWidgets('shows an empty state without messages', (tester) async {
    await _pump(tester);
    expect(find.text('No messages yet'), findsOneWidget);
    expect(find.textContaining('only seen by the other side'), findsOneWidget);
  });

  testWidgets('renders both sides, a day divider and times', (tester) async {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 9, 5);
    await _pump(
      tester,
      initial: [
        _msg('1', 'Hello there', at: at),
        _msg(
          '2',
          'Hi, can you open the report?',
          mine: true,
          at: at.add(const Duration(minutes: 1)),
        ),
        _msg('3', 'Sure', at: at.add(const Duration(minutes: 20))),
      ],
    );
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Hello there'), findsOneWidget);
    expect(find.text('Hi, can you open the report?'), findsOneWidget);
    expect(find.text('Sure'), findsOneWidget);
    expect(find.text('09:05'), findsOneWidget);
    expect(find.text('09:06'), findsOneWidget);
    expect(find.text('09:25'), findsOneWidget);
    // Mine on the right, theirs on the left.
    expect(
      tester.getCenter(find.text('Hi, can you open the report?')).dx,
      greaterThan(tester.getCenter(find.text('Hello there')).dx),
    );
  });

  testWidgets('messages close together share one time stamp', (tester) async {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 14, 0);
    await _pump(
      tester,
      initial: [
        _msg('1', 'one', at: at),
        _msg('2', 'two', at: at.add(const Duration(seconds: 20))),
        _msg('3', 'three', at: at.add(const Duration(seconds: 40))),
      ],
    );
    // Only the last message of the group carries the time.
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsOneWidget);
    expect(find.text('14:00'), findsOneWidget);
  });

  testWidgets('yesterday gets its own divider label', (tester) async {
    final y = DateTime.now().subtract(const Duration(days: 1));
    await _pump(tester, initial: [_msg('1', 'old', at: y)]);
    expect(find.text('Yesterday'), findsOneWidget);
  });

  testWidgets('long messages wrap inside the panel', (tester) async {
    final long = List.filled(40, 'wrapping').join(' ');
    await _pump(tester, initial: [_msg('1', long)]);
    expect(tester.takeException(), isNull);
    final size = tester.getSize(find.text(long));
    expect(size.width, lessThanOrEqualTo(420 * 0.8));
    expect(size.height, greaterThan(40));
  });

  testWidgets('the send button follows the text and sends', (tester) async {
    final chat = await _pump(tester);
    expect(tester.widget<FilledButton>(_sendButton).onPressed, isNull);

    await tester.enterText(_field, '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(_sendButton).onPressed, isNull);

    await tester.enterText(_field, '  hello  ');
    await tester.pump();
    expect(tester.widget<FilledButton>(_sendButton).onPressed, isNotNull);
    await tester.tap(_sendButton);
    await settle(tester);
    expect(chat.sent, ['hello']);
    expect(tester.widget<TextField>(_field).controller!.text, isEmpty);
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('No messages yet'), findsNothing);
  });

  testWidgets('Enter sends, Shift+Enter does not', (tester) async {
    final chat = await _pump(tester);
    await tester.tap(_field);
    await tester.enterText(_field, 'first');
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(tester);
    expect(chat.sent, isEmpty);
    expect(tester.widget<TextField>(_field).controller!.text, 'first');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(chat.sent, ['first']);
    expect(tester.widget<TextField>(_field).controller!.text, isEmpty);
  });

  testWidgets('Enter on an empty composer sends nothing', (tester) async {
    final chat = await _pump(tester);
    await tester.tap(_field);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(chat.sent, isEmpty);
  });

  testWidgets('a failed send keeps the text and says so', (tester) async {
    final chat = await _pump(tester);
    chat.failNext = true;
    await tester.enterText(_field, 'important');
    await tester.pump();
    await tester.tap(_sendButton);
    await settle(tester);
    expect(find.text('The message was not sent. Try again.'), findsOneWidget);
    expect(tester.widget<TextField>(_field).controller!.text, 'important');

    await tester.tap(_sendButton);
    await settle(tester);
    expect(chat.sent, ['important']);
    expect(find.text('The message was not sent. Try again.'), findsNothing);
  });

  testWidgets('incoming messages appear live', (tester) async {
    final chat = await _pump(tester);
    chat.receive(_msg('x', 'ping from the other side'));
    await settle(tester);
    expect(find.text('ping from the other side'), findsOneWidget);
  });

  testWidgets('new messages while scrolled up show a jump button', (tester) async {
    final now = DateTime.now();
    final many = [
      for (var i = 0; i < 40; i++)
        _msg(
          '$i',
          'message number $i',
          mine: i.isEven,
          at: now.subtract(Duration(hours: 40 - i)),
        ),
    ];
    final chat = await _pump(tester, initial: many, size: const Size(420, 400));
    expect(find.text('message number 39'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pump();
    chat.receive(_msg('new', 'something new'));
    await settle(tester);
    expect(find.text('New messages'), findsOneWidget);

    await tester.tap(find.text('New messages'));
    await settle(tester);
    expect(find.text('New messages'), findsNothing);
    expect(find.text('something new'), findsOneWidget);
  });

  testWidgets('own message while scrolled up jumps to the end', (tester) async {
    final now = DateTime.now();
    final many = [
      for (var i = 0; i < 40; i++)
        _msg('$i', 'message number $i', at: now.subtract(Duration(hours: 40 - i))),
    ];
    final chat = await _pump(tester, initial: many, size: const Size(420, 400));
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pump();
    await tester.enterText(_field, 'mine');
    await tester.pump();
    await tester.tap(_sendButton);
    await settle(tester);
    expect(chat.sent, ['mine']);
    expect(find.text('mine'), findsOneWidget);
  });

  testWidgets('is available in Chinese and in dark mode', (tester) async {
    await _pump(
      tester,
      locale: const Locale('zh'),
      brightness: Brightness.dark,
    );
    expect(find.text('还没有消息'), findsOneWidget);
    expect(find.text('输入消息…'), findsOneWidget);
    expect(find.text('回车发送，Shift+回车换行'), findsOneWidget);
  });

  testWidgets('fits the smallest panel', (tester) async {
    await _pump(tester, size: const Size(320, 300));
    expect(tester.takeException(), isNull);
  });
}
