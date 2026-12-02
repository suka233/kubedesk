import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_live.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<HostEnv> _pump(WidgetTester tester, {Size size = const Size(460, 1500)}) async {
  final env = await HostEnv.create(tester);
  await pumpApp(
    tester,
    const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
    size: size,
  );
  return env;
}

final _row = find.byKey(const ValueKey('host-card-group-chat'));
final _button = find.byKey(const ValueKey('host-card-group-chat-button'));
final _box = find.byKey(const ValueKey('host-card-group-chat-box'));

void main() {
  group('the chat of several controllers on the card', () {
    testWidgets('is one row for the group, and the rows of the controllers have no chat button', (
      tester,
    ) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final sam = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      expect(_row, findsOneWidget);
      expect(find.text('Group chat'), findsOneWidget);
      expect(find.text('2 people'), findsOneWidget);
      expect(find.text('Chat with everyone controlling this computer'), findsOneWidget);
      expect(find.byKey(ValueKey('host-card-chat-${alex.sessionId}')), findsNothing);
      expect(find.byKey(ValueKey('host-card-chat-${sam.sessionId}')), findsNothing);
      expect(_box, findsNothing);
    });

    testWidgets('counts for the group, shows who wrote last, and opening reads it', (tester) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final sam = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);

      env.client.simulateHostChatMessage(alex.sessionId, 'Can you see it?');
      env.client.simulateHostChatMessage(sam.sessionId, 'Me too');
      await _flush(tester);
      expect(HostLive.of(env.client).unread, 2);
      expect(find.descendant(of: _button, matching: find.text('2')), findsOneWidget);
      expect(find.text('Sam: Me too'), findsOneWidget);

      await tester.tap(_button);
      await _flush(tester);
      await _flush(tester);
      expect(_box, findsOneWidget);
      expect(HostLive.of(env.client).unread, 0);
      expect(find.byType(KdCountBadge), findsNothing);
      // One conversation, each message with the name of whoever wrote it.
      expect(find.text('Can you see it?'), findsOneWidget);
      expect(find.text('Me too'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-author-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-author-2')), findsOneWidget);
      // The note about what came before is there too.
      expect(find.text('Messages from before you joined are not shown'), findsOneWidget);

      // The person here writes to all of them.
      await tester.enterText(find.byType(TextField), 'Yes, go ahead');
      await tester.pump();
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded));
      await _flush(tester);
      final sent = env.client.hostGroupChat!.messages.last;
      expect(sent.text, 'Yes, go ahead');
      expect(sent.sender.kind, CollaborationParticipantKind.local);
      expect(find.text('Yes, go ahead'), findsOneWidget);
    });

    testWidgets('a message that comes while it is open is not unread', (tester) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      await tester.tap(_button);
      await _flush(tester);
      await _flush(tester);
      env.client.simulateHostChatMessage(alex.sessionId, 'While you look');
      await _flush(tester);
      expect(HostLive.of(env.client).unread, 0);
      expect(find.text('While you look'), findsOneWidget);
    });

    testWidgets('is the same box when it is closed and opened again', (tester) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      env.client.simulateHostChatMessage(alex.sessionId, 'First');
      await tester.tap(_button);
      await _flush(tester);
      await _flush(tester);
      await tester.tap(_button);
      await _flush(tester);
      expect(_box, findsNothing);
      env.client.simulateHostChatMessage(alex.sessionId, 'Second');
      await _flush(tester);
      expect(HostLive.of(env.client).unread, 1);
      await tester.tap(_button);
      await _flush(tester);
      await _flush(tester);
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsOneWidget);
    });

    testWidgets('with only one controller it stays on its row, as it always was', (tester) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      expect(_row, findsNothing);
      expect(find.byKey(ValueKey('host-card-chat-${alex.sessionId}')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('host-card-chat-${alex.sessionId}')));
      await _flush(tester);
      await _flush(tester);
      // Between two there are no names and no note about what came before.
      env.client.simulateHostChatMessage(alex.sessionId, 'Hello');
      await _flush(tester);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-author-1')), findsNothing);
      expect(find.text('Messages from before you joined are not shown'), findsNothing);
    });

    testWidgets('goes back to the row when the others leave, and keeps what was said', (
      tester,
    ) async {
      final env = await _pump(tester);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final sam = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      env.client.simulateHostChatMessage(alex.sessionId, 'Before');
      await _flush(tester);
      expect(_row, findsOneWidget);
      await env.client.disconnectHostSession(sam.sessionId);
      await _flush(tester);
      expect(_row, findsNothing);
      expect(find.byKey(ValueKey('host-card-chat-${alex.sessionId}')), findsOneWidget);
      expect(HostLive.of(env.client).chat!.entries.map((e) => e.text), ['Before']);
    });

    testWidgets('reads in Chinese and dark, in a narrow window, without overflowing', (
      tester,
    ) async {
      final env = await _pump(tester, size: const Size(340, 1500));
      await env.useChineseAndDark(tester);
      final alex = env.client.simulateHostSession(controllerName: '小李');
      env.client.simulateHostSession(controllerName: '小王');
      await _flush(tester);
      expect(find.text('群聊'), findsOneWidget);
      expect(find.text('2 人'), findsOneWidget);
      env.client.simulateHostChatMessage(alex.sessionId, '能看到吗');
      await _flush(tester);
      await tester.tap(_button);
      await _flush(tester);
      await _flush(tester);
      expect(find.text('能看到吗'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
