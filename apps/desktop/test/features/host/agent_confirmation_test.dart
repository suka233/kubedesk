import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/agent_confirmation_page.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

AgentConfirmation _confirmation({
  String summary = 'ls -la ~/projects',
  String method = 'exec',
  DateTime? requestedAt,
  DateTime? expiresAt,
}) => AgentConfirmation(
  id: 'c1',
  sessionId: 's1',
  peerName: 'Example agent',
  method: method,
  summary: summary,
  requestedAt: requestedAt ?? DateTime.now(),
  expiresAt: expiresAt,
);

/// A clock the test moves by hand.
class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

/// Records what the page reports.
class _Answers {
  final List<bool> given = [];
  int closed = 0;

  Future<void> answer(bool allow) async => given.add(allow);
  void close() => closed++;
}

Future<_Answers> _pumpPage(
  WidgetTester tester,
  AgentConfirmation confirmation, {
  Size size = const Size(460, 560),
  DateTime Function()? now,
}) async {
  final answers = _Answers();
  await pumpApp(
    tester,
    AgentConfirmationPage(
      confirmation: confirmation,
      onAnswer: answers.answer,
      onClose: answers.close,
      now: now ?? DateTime.now,
    ),
    size: size,
  );
  return answers;
}

/// Moves the clock by [by] and lets the page's one-second timer fire.
Future<void> _advance(WidgetTester tester, _Clock clock, Duration by) async {
  clock.value = clock.value.add(by);
  await tester.pump(const Duration(seconds: 1));
}

Color? _countdownColor(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text)).style?.color;

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void main() {
  group('agent confirmation page', () {
    testWidgets('shows who asks, what, the details and the warning', (tester) async {
      await HostEnv.create(tester);
      await _pumpPage(
        tester,
        _confirmation(method: 'files.upload', summary: '~/report.pdf -> /srv/uploads'),
      );

      expect(find.text('Example agent asks for your confirmation'), findsOneWidget);
      expect(find.text('files.upload'), findsOneWidget);
      expect(find.text('~/report.pdf -> /srv/uploads'), findsOneWidget);
      expect(find.text('Just now'), findsOneWidget);
      expect(
        find.text(
          'Only allow what you recognise. The agent waits for your answer; if time runs out, the request is refused.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Deny'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Allow'), findsOneWidget);
    });

    testWidgets('a long command stays in a scrollable box', (tester) async {
      await HostEnv.create(tester);
      final long = List.generate(40, (i) => 'line $i').join('\n');
      await _pumpPage(tester, _confirmation(summary: long));
      expect(tester.takeException(), isNull);
      final box = tester.getSize(
        find.ancestor(of: find.byType(SelectableText).last, matching: find.byType(Container)).first,
      );
      expect(box.height, lessThanOrEqualTo(13 * 1.5 * 8 + 20 + 1));
    });

    testWidgets('an empty summary says so instead of showing an empty box', (tester) async {
      await HostEnv.create(tester);
      await _pumpPage(tester, _confirmation(summary: '  '));
      expect(find.text('No details were given.'), findsOneWidget);
    });

    testWidgets('Allow answers yes once and closes', (tester) async {
      await HostEnv.create(tester);
      final answers = await _pumpPage(tester, _confirmation());
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Deny'), warnIfMissed: false);
      await _flush(tester);
      expect(answers.given, [true]);
      expect(answers.closed, 1);
    });

    testWidgets('Deny, and Escape, answer no; Deny has the focus', (tester) async {
      await HostEnv.create(tester);
      var answers = await _pumpPage(tester, _confirmation());
      expect(
        tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Deny')).autofocus,
        isTrue,
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Deny'));
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);

      await tester.pumpWidget(const SizedBox());
      answers = await _pumpPage(tester, _confirmation());
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Enter on the initial focus denies, it never allows by accident', (tester) async {
      await HostEnv.create(tester);
      final answers = await _pumpPage(tester, _confirmation());
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _flush(tester);
      expect(answers.given, [false]);
    });

    testWidgets('reads in Chinese and dark without overflowing', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      await _pumpPage(tester, _confirmation(summary: 'rm -rf ~/Downloads/old && echo done'));
      expect(tester.takeException(), isNull);
      expect(find.text('Example agent 请求你的确认'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('允许'), findsOneWidget);
    });
  });

  group('countdown', () {
    final start = DateTime(2026, 11, 17, 10);

    testWidgets('a confirmation without a deadline shows no countdown', (tester) async {
      await HostEnv.create(tester);
      await _pumpPage(tester, _confirmation());
      expect(find.textContaining('Refused automatically'), findsNothing);
      expect(find.byType(KdProgressBar), findsNothing);
    });

    testWidgets('counts down once a second, with a bar that runs down', (tester) async {
      await HostEnv.create(tester);
      final clock = _Clock(start);
      await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 60))),
        now: clock.call,
      );
      expect(find.text('Refused automatically in 60 s'), findsOneWidget);
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).value, 1.0);

      await _advance(tester, clock, const Duration(seconds: 15));
      expect(find.text('Refused automatically in 45 s'), findsOneWidget);
      final bar = tester.widget<KdProgressBar>(find.byType(KdProgressBar));
      expect(bar.value, closeTo(0.75, 0.001));
      expect(bar.tone, KdTone.warning);
    });

    testWidgets('the last ten seconds turn urgent', (tester) async {
      await HostEnv.create(tester);
      final clock = _Clock(start);
      await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 30))),
        now: clock.call,
      );
      final danger = tester.element(find.byType(AgentConfirmationPage)).kd.danger;

      await _advance(tester, clock, const Duration(seconds: 19));
      expect(find.text('Refused automatically in 11 s'), findsOneWidget);
      expect(_countdownColor(tester, 'Refused automatically in 11 s'), isNot(danger));
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).tone, KdTone.warning);

      await _advance(tester, clock, const Duration(seconds: 1));
      expect(find.text('Refused automatically in 10 s'), findsOneWidget);
      expect(_countdownColor(tester, 'Refused automatically in 10 s'), danger);
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).tone, KdTone.danger);
    });

    testWidgets('at zero it says the request was refused and answers nothing', (tester) async {
      await HostEnv.create(tester);
      final clock = _Clock(start);
      final answers = await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 5))),
        now: clock.call,
      );
      await _advance(tester, clock, const Duration(seconds: 5));

      expect(find.text('Time is up. The request was refused.'), findsOneWidget);
      expect(find.textContaining('Refused automatically'), findsNothing);
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).value, 0.0);
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Allow')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Deny')).onPressed,
        isNull,
      );
      expect(answers.given, isEmpty);
      expect(answers.closed, 0);

      // Escape only closes: the core has decided already.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(answers.given, isEmpty);
      expect(answers.closed, 1);
    });

    testWidgets('a deadline that has passed already opens in the expired state', (tester) async {
      await HostEnv.create(tester);
      final clock = _Clock(start.add(const Duration(minutes: 2)));
      await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 60))),
        now: clock.call,
      );
      expect(find.text('Time is up. The request was refused.'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Allow')).onPressed,
        isNull,
      );
    });

    testWidgets('answering stops the clock', (tester) async {
      await HostEnv.create(tester);
      final clock = _Clock(start);
      final answers = await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 20))),
        now: clock.call,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);
      await _advance(tester, clock, const Duration(seconds: 30));
      expect(answers.given, [true]);
      expect(find.text('Time is up. The request was refused.'), findsNothing);
    });

    testWidgets('reads in Chinese and dark, also when time is up', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final clock = _Clock(start);
      await _pumpPage(
        tester,
        _confirmation(requestedAt: start, expiresAt: start.add(const Duration(seconds: 12))),
        now: clock.call,
      );
      expect(find.text('12 秒后自动拒绝'), findsOneWidget);
      await _advance(tester, clock, const Duration(seconds: 12));
      expect(find.text('已超时，请求已被拒绝。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('coordinator', () {
    testWidgets('opens a top-most window per confirmation and answers through it', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation(method: 'exec')!;
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Agent confirmation');
      expect(coordinator.openWindows, [aux.viewId]);

      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(460, 560));
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);

      expect(env.client.mockAgentAnswers, [(confirmation.id, true)]);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.calls, contains('close:${aux.viewId}'));
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('closing the window without an answer denies', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation()!;
      await _flush(tester);
      env.host.emit(WindowClosed(env.workspace.auxWindows.keys.single));
      await _flush(tester);

      expect(env.client.mockAgentAnswers, [(confirmation.id, false)]);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.client.mockPendingConfirmations, isEmpty);
    });

    testWidgets('each confirmation gets its own window and its own answer', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final first = env.client.simulateAgentConfirmation(method: 'exec')!;
      final second = env.client.simulateAgentConfirmation(method: 'files.upload')!;
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(2));

      // Deny the second one by closing its window; the first stays open.
      final secondWindow = coordinator.openWindows.last;
      env.host.emit(WindowClosed(secondWindow));
      await _flush(tester);
      expect(env.client.mockAgentAnswers, [(second.id, false)]);
      expect(env.workspace.auxWindows, hasLength(1));
      expect(env.client.mockPendingConfirmations.single.id, first.id);
    });

    testWidgets('an answer after the core gave up is dropped and the window closes', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation()!;
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(460, 560));

      // The core refused it already (no longer pending), then the user clicks.
      await env.client.answerAgentConfirmation(confirmation.id, allow: false);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);

      expect(tester.takeException(), isNull);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.client.mockAgentAnswers, [(confirmation.id, false)]);
    });

    testWidgets('a confirmation the core resolved closes only its own window, unanswered', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final first = env.client.simulateAgentConfirmation(method: 'exec')!;
      final second = env.client.simulateAgentConfirmation(method: 'files.upload')!;
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(2));
      final firstWindow = coordinator.openWindows.first;
      final secondWindow = coordinator.openWindows.last;

      env.client.expireAgentConfirmation(first.id);
      await _flush(tester);

      expect(env.workspace.auxWindows.keys, [secondWindow]);
      expect(env.host.calls, contains('close:$firstWindow'));
      expect(env.host.calls, isNot(contains('close:$secondWindow')));
      expect(coordinator.openWindows, [secondWindow]);
      // Nobody answered for the expired one; the other is still waiting.
      expect(env.client.mockAgentAnswers, isEmpty);
      expect(env.client.mockPendingConfirmations.single.id, second.id);
    });

    testWidgets('switching agent access off closes every window that waits', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      env.client.simulateAgentConfirmation();
      env.client.simulateAgentConfirmation(method: 'files.upload');
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(2));

      await env.client.setAgentEnabled(false);
      await _flush(tester);

      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      expect(env.client.mockAgentAnswers, isEmpty);
    });

    testWidgets('a confirmation resolved while its window is still opening is closed too', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation()!;
      env.client.expireAgentConfirmation(confirmation.id);
      await _flush(tester);
      await _flush(tester);

      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      expect(env.client.mockAgentAnswers, isEmpty);
    });

    testWidgets('a closed notice for an answered confirmation is ignored', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation()!;
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(460, 560));
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);
      expect(env.client.mockAgentAnswers, [(confirmation.id, true)]);

      env.client.expireAgentConfirmation(confirmation.id);
      await _flush(tester);
      expect(tester.takeException(), isNull);
      expect(env.client.mockAgentAnswers, [(confirmation.id, true)]);
    });

    testWidgets('after dispose a resolved confirmation no longer touches the windows', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      await pumpApp(tester, const SizedBox());
      final confirmation = env.client.simulateAgentConfirmation()!;
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));

      unawaited(coordinator.dispose());
      await _flush(tester);
      env.client.expireAgentConfirmation(confirmation.id);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('a confirmation is denied when no window can be opened', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      final failing = Workspace(host: _NoWindowsHost());
      await tester.runAsync(failing.init);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: failing,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final confirmation = env.client.simulateAgentConfirmation()!;
      await _flush(tester);
      expect(env.client.mockAgentAnswers, [(confirmation.id, false)]);
    });
  });

  group('paused bar', () {
    testWidgets('shows while local input has paused the agent, and only then', (tester) async {
      final env = await HostEnv.create(tester);
      await env.client.setAgentEnabled(true);
      await pumpApp(
        tester,
        const Column(
          children: [
            HostBanner(),
            Expanded(child: Center(child: Text('content'))),
          ],
        ),
      );
      expect(tester.getSize(find.byType(HostBanner)).height, 0);

      env.client.simulateAgentPaused(true);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text("Someone is using this computer. The agent's mouse and keyboard are paused."),
        findsOneWidget,
      );

      env.client.simulateAgentPaused(false);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Someone is using this computer'), findsNothing);
      expect(tester.getSize(find.byType(HostBanner)).height, 0);
    });

    testWidgets('is shown in Chinese', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      await env.client.setAgentEnabled(true);
      await pumpApp(tester, const HostBanner(), size: const Size(500, 200));
      env.client.simulateAgentPaused(true);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('检测到本机有人操作，智能体的鼠标键盘已暂停'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// A window host that cannot create windows.
class _NoWindowsHost extends FakeWindowHost {
  @override
  Future<int> createWindow(CreateWindowSpec spec) => Future.error(StateError('no windows'));

  @override
  Future<WindowCapabilities> capabilities() async => const WindowCapabilities();
}
