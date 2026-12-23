import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_live.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/util/labels.dart';

import '../home/_harness.dart' show pumpApp, settleMenu;
import '_host_harness.dart';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<HostEnv> _pump(WidgetTester tester, {Size size = const Size(420, 900)}) async {
  final env = await HostEnv.create(tester);
  await pumpApp(
    tester,
    const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
    size: size,
  );
  return env;
}

Switch _switch(WidgetTester tester, SessionPermission p) =>
    tester.widget<Switch>(find.byKey(ValueKey('host-permission-${p.name}')));

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.expand_more_rounded).first);
  await _flush(tester);
}

void main() {
  testWidgets('renders nothing, not even a gap, while nobody controls the computer', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byType(KdCard), findsNothing);
    expect(tester.getSize(find.byType(HostSessionsCard)), Size.zero);
  });

  testWidgets('lists the session with who, since when and how much is allowed', (tester) async {
    final env = await _pump(tester);
    env.client.simulateHostSession(controllerName: 'Admin Console');
    await _flush(tester);

    expect(find.text('CONTROLLING THIS COMPUTER'), findsOneWidget);
    expect(find.text('Admin Console'), findsOneWidget);
    expect(find.text(env.client.currentHostSessions.single.controllerId), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Since \d\d:\d\d · \d+ s$')), findsOneWidget);
    // View, input, clipboard and file grant nine operations, including annotation.
    expect(find.text('9 on · up to 9 approved'), findsOneWidget);
    expect(find.text('Disconnect'), findsOneWidget);
    // Collapsed: no switches yet.
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('expanding shows one switch per permission, in the approved state', (tester) async {
    final env = await _pump(tester);
    env.client.simulateHostSession(
      permissions: const {Permission.view, Permission.input, Permission.audio},
    );
    await _flush(tester);
    await _expand(tester);

    expect(find.byType(Switch), findsNWidgets(sessionTogglePermissions.length));
    for (final p in [
      SessionPermission.view,
      SessionPermission.input,
      SessionPermission.audio,
      SessionPermission.chat,
      SessionPermission.privacy,
      SessionPermission.annotation,
    ]) {
      expect(_switch(tester, p).value, isTrue, reason: p.name);
    }
    for (final p in [
      SessionPermission.clipboardRead,
      SessionPermission.fileWrite,
      SessionPermission.restart,
      SessionPermission.terminal,
      SessionPermission.tunnel,
    ]) {
      expect(_switch(tester, p).value, isFalse, reason: p.name);
    }
    expect(find.text('Lock, sign out, restart'), findsOneWidget);

    await tester.tap(find.byTooltip('Hide permissions'));
    await _flush(tester);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('switching an item off narrows the grant through the bridge', (tester) async {
    final env = await _pump(tester);
    final info = env.client.simulateHostSession();
    await _flush(tester);
    await _expand(tester);

    await tester.tap(find.byKey(const ValueKey('host-permission-clipboardWrite')));
    await _flush(tester);

    expect(env.client.hostPermissionCalls, hasLength(1));
    final (id, granted) = env.client.hostPermissionCalls.single;
    expect(id, info.sessionId);
    expect(granted, hasLength(8));
    expect(granted, isNot(contains(SessionPermission.clipboardWrite)));
    expect(granted, contains(SessionPermission.clipboardRead));
    expect(_switch(tester, SessionPermission.clipboardWrite).value, isFalse);
    expect(find.text('8 on · up to 9 approved'), findsOneWidget);
  });

  testWidgets('the switches follow what the bridge reports, not a local copy', (tester) async {
    final env = await _pump(tester);
    final info = env.client.simulateHostSession();
    await _flush(tester);
    await _expand(tester);
    expect(_switch(tester, SessionPermission.privacy).value, isTrue);

    // The core changes the grants on its own: the switches and the count follow.
    await env.client.setHostPermissions(
      info.sessionId,
      info.sessionPermissions.difference({SessionPermission.privacy, SessionPermission.fileWrite}),
    );
    await _flush(tester);
    expect(_switch(tester, SessionPermission.privacy).value, isFalse);
    expect(_switch(tester, SessionPermission.fileWrite).value, isFalse);
    expect(_switch(tester, SessionPermission.fileRead).value, isTrue);
    expect(find.text('7 on · up to 9 approved'), findsOneWidget);
  });

  testWidgets('while a change is in flight the session switches wait', (tester) async {
    final env = await _pump(tester);
    final info = env.client.simulateHostSession();
    await _flush(tester);
    await _expand(tester);
    final hold = Completer<void>();
    env.client.holdNextHostPermissions = hold;

    await tester.tap(find.byKey(const ValueKey('host-permission-clipboardWrite')));
    await _flush(tester);
    // Nothing moved yet and nothing can be changed meanwhile.
    expect(_switch(tester, SessionPermission.clipboardWrite).value, isTrue);
    expect(_switch(tester, SessionPermission.clipboardWrite).onChanged, isNull);
    expect(_switch(tester, SessionPermission.input).onChanged, isNull);
    expect(env.client.hostPermissionCalls, hasLength(1));

    hold.complete();
    await _flush(tester);
    await _flush(tester);
    expect(_switch(tester, SessionPermission.clipboardWrite).value, isFalse);
    expect(_switch(tester, SessionPermission.input).onChanged, isNotNull);
    expect(
      env.client.currentHostSessions.single.sessionPermissions,
      info.sessionPermissions.difference({SessionPermission.clipboardWrite}),
    );
  });

  testWidgets('an item can be restored, but only within what was approved', (tester) async {
    final env = await _pump(tester);
    env.client.simulateHostSession(permissions: const {Permission.view, Permission.input});
    await _flush(tester);
    await _expand(tester);

    final audio = _switch(tester, SessionPermission.audio);
    expect(audio.value, isFalse);
    expect(audio.onChanged, isNull);
    await tester.tap(find.byKey(const ValueKey('host-permission-audio')), warnIfMissed: false);
    await _flush(tester);
    expect(env.client.hostPermissionCalls, isEmpty);
    await tester.longPress(find.text('Audio'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Not part of what you approved'), findsOneWidget);

    // Off and back on again works for an approved item.
    await tester.tap(find.byKey(const ValueKey('host-permission-input')));
    await _flush(tester);
    expect(_switch(tester, SessionPermission.input).value, isFalse);
    await tester.tap(find.byKey(const ValueKey('host-permission-input')));
    await _flush(tester);
    expect(_switch(tester, SessionPermission.input).value, isTrue);
    expect(env.client.hostPermissionCalls.last.$2, contains(SessionPermission.input));
  });

  testWidgets('a refused change leaves the switch as it was and explains', (tester) async {
    final env = await _pump(tester);
    env.client.simulateHostSession();
    await _flush(tester);
    await _expand(tester);
    env.client.failNextHostPermissions = const KdError(KdErrorCode.permissionDenied);

    await tester.tap(find.byKey(const ValueKey('host-permission-input')));
    await _flush(tester);
    await _flush(tester);

    expect(_switch(tester, SessionPermission.input).value, isTrue);
    expect(_switch(tester, SessionPermission.input).onChanged, isNotNull);
    expect(find.text('Could not change this permission. Try again.'), findsOneWidget);
    expect(find.text('9 on · up to 9 approved'), findsOneWidget);
  });

  testWidgets('Disconnect ends the session and the card goes away', (tester) async {
    final env = await _pump(tester);
    env.client.simulateHostSession(controllerName: 'Alice');
    await _flush(tester);

    await tester.tap(find.text('Disconnect'));
    await _flush(tester);
    await _flush(tester);
    expect(env.client.currentHostSessions, isEmpty);
    expect(find.byType(KdCard), findsNothing);
  });

  testWidgets('each session keeps its own expansion and grants', (tester) async {
    final env = await _pump(tester, size: const Size(420, 1600));
    env.client
      ..simulateHostSession(controllerName: 'Alice')
      ..simulateHostSession(controllerName: 'Bob', permissions: const {Permission.view});
    await _flush(tester);

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('9 on · up to 9 approved'), findsOneWidget);
    expect(find.text('2 on · up to 2 approved'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.expand_more_rounded).last);
    await _flush(tester);
    expect(find.byType(Switch), findsNWidgets(sessionTogglePermissions.length));
    // Bob only got viewing: everything else is outside what was approved.
    expect(_switch(tester, SessionPermission.input).onChanged, isNull);
    expect(_switch(tester, SessionPermission.voice).onChanged, isNull);

    await env.client.disconnectHostSession(env.client.currentHostSessions.last.sessionId);
    await _flush(tester);
    await _flush(tester);
    expect(find.text('Bob'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('reads in Chinese and dark without overflowing', (tester) async {
    final env = await _pump(tester);
    await env.useChineseAndDark(tester);
    env.client.simulateHostSession(controllerName: '小李', permissions: Permission.values.toSet());
    await _flush(tester);
    await _expand(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('正在控制这台电脑'), findsOneWidget);
    expect(find.text('断开连接'), findsOneWidget);
    expect(find.text('锁屏、注销、重启'), findsOneWidget);
    expect(find.textContaining('本次最多批准'), findsOneWidget);
    await settleMenu(tester);
  });
  group('what the card says about the session', () {
    testWidgets('platform, source and path sit with the session', (tester) async {
      final env = await _pump(tester);
      env.client.simulateHostSession(
        controllerName: 'Unattended Desk',
        controllerPlatform: DevicePlatform.macos,
        path: LinkPath.relayQuic,
        approval: SessionApproval.automatic,
      );
      await _flush(tester);

      expect(find.byIcon(Icons.laptop_mac_rounded), findsOneWidget);
      expect(find.textContaining('Auto-allowed: unattended access'), findsOneWidget);
      expect(find.textContaining('Via relay'), findsOneWidget);
    });

    testWidgets('a controller with no name of its own is described, not repeated', (tester) async {
      final env = await _pump(tester);
      env.client.simulateHostSession(controllerName: '', controllerId: '482907133');
      await _flush(tester);

      expect(find.text('Windows device'), findsOneWidget);
      expect(find.text('482907133'), findsOneWidget);
    });

    testWidgets('the permission note appears with the switches when some were never approved', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.client.simulateHostSession();
      await _flush(tester);
      expect(find.textContaining('Greyed-out items'), findsNothing);

      await _expand(tester);
      expect(
        find.text(
          'Greyed-out items are outside what you approved. They need to reconnect and ask again.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the activity of the controller lights a small icon', (tester) async {
      final env = await _pump(tester);
      final info = env.client.simulateHostSession();
      await _flush(tester);
      expect(find.byIcon(Icons.mouse_outlined), findsNothing);

      env.client.simulateHostActivity(info.sessionId, HostActivityKind.input);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byIcon(Icons.mouse_outlined), findsOneWidget);
    });
  });

  group('how long it has lasted', () {
    testWidgets('the card and the pill show the same time, from the first second on', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession();
      final clock = ManualClock.install(info.startedAt);
      await pumpApp(
        tester,
        const Column(
          children: [
            HostControlPill(),
            Expanded(child: SingleChildScrollView(child: HostSessionsCard(gap: 20))),
          ],
        ),
        size: const Size(520, 900),
      );
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('host-pill')));
      await tester.pumpAndSettle();

      String pill() => tester
          .widget<Text>(find.byKey(ValueKey('host-pill-since-${info.sessionId}')))
          .textSpan!
          .toPlainText()
          .split('Connected for ')
          .last;
      String card() => tester
          .widget<Text>(find.byKey(ValueKey('host-card-since-${info.sessionId}')))
          .data!
          .split(' · ')
          .last;

      expect(pill(), '1 s');
      expect(card(), '1 s');

      // A tick later both have moved: the card is not stuck where it began.
      await clock.advance(tester, const Duration(seconds: 2));
      expect(pill(), '2 s');
      expect(card(), '2 s');

      await clock.advance(tester, const Duration(seconds: 54));
      expect(pill(), '56 s');
      expect(card(), pill());

      // Nothing that could be read as the time of day.
      await clock.advance(tester, const Duration(hours: 21, minutes: 7));
      expect(pill(), '21 h 7 min');
      expect(card(), pill());
    });
  });

  group('chat from the card', () {
    testWidgets('an unread message shows on the button, and opening it reads the chat', (
      tester,
    ) async {
      final env = await _pump(tester, size: const Size(460, 1100));
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      final button = find.byKey(ValueKey('host-card-chat-${info.sessionId}'));
      expect(button, findsOneWidget);

      env.client.simulateHostChatMessage(info.sessionId, 'Can you see my screen?');
      await _flush(tester);
      expect(find.text('1'), findsOneWidget);
      expect(find.byTooltip('1 new message'), findsOneWidget);

      await tester.tap(button);
      await _flush(tester);
      await _flush(tester);
      expect(find.byKey(ValueKey('host-card-chat-box-${info.sessionId}')), findsOneWidget);
      expect(find.text('Can you see my screen?'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(HostLive.of(env.client).unread, 0);

      await tester.enterText(find.byType(TextField), 'Yes, I can.');
      await tester.pump();
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded));
      await _flush(tester);
      expect(env.client.hostGroupChat!.messages.last.text, 'Yes, I can.');

      // Closing it folds the box away again.
      await tester.tap(button);
      await _flush(tester);
      expect(find.byKey(ValueKey('host-card-chat-box-${info.sessionId}')), findsNothing);
    });

    testWidgets('reads in Chinese and dark without overflowing', (tester) async {
      final env = await _pump(tester, size: const Size(380, 1100));
      await env.useChineseAndDark(tester);
      final info = env.client.simulateHostSession(controllerName: '小李');
      await _flush(tester);
      await tester.tap(find.byKey(ValueKey('host-card-chat-${info.sessionId}')));
      await _flush(tester);
      await _flush(tester);

      expect(tester.takeException(), isNull);
      expect(
        find.text('还没有消息。可以跟正在控制这台电脑的人打个招呼。'),
        findsOneWidget,
      );
    });
  });
}
