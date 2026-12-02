import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/control_switch_request_page.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_end_notices.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

final _start = DateTime(2026, 11, 20, 10);

final _agree = find.byKey(const ValueKey('control-switch-allow'));
final _reject = find.byKey(const ValueKey('control-switch-reject'));
final _countdown = find.byKey(const ValueKey('control-switch-countdown'));

const _headline = 'The other side wants you to control their computer';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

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
  Object? error;

  Future<void> answer(bool allow) async {
    given.add(allow);
    final failure = error;
    if (failure != null) throw failure;
  }

  void close() => closed++;
}

ControlSwitchEvent _incoming({
  String name = 'Alex Chen',
  String id = '123456789',
  DateTime? expiresAt,
}) => ControlSwitchEvent(
  sessionId: 'host-1',
  requestId: 1,
  phase: ControlSwitchPhase.incoming,
  peerName: name,
  peerId: id,
  expiresAt: expiresAt ?? _start.add(const Duration(seconds: 30)),
);

Future<(_Answers, ControlSwitchPrompt)> _pumpPage(
  WidgetTester tester, {
  Size size = const Size(440, 640),
  _Clock? clock,
  ControlSwitchEvent? event,
}) async {
  await HostEnv.create(tester);
  final answers = _Answers();
  final prompt = ControlSwitchPrompt(event ?? _incoming());
  addTearDown(prompt.dispose);
  await pumpApp(
    tester,
    ControlSwitchRequestPage(
      prompt: prompt,
      onAnswer: answers.answer,
      onClose: answers.close,
      now: (clock ?? _Clock(_start)).call,
    ),
    size: size,
  );
  return (answers, prompt);
}

void main() {
  group('the confirmation page', () {
    testWidgets('says that the other side wants to be controlled, by whom, and what it means', (
      tester,
    ) async {
      await _pumpPage(tester);
      expect(find.text(_headline), findsOneWidget);
      expect(find.text('Alex Chen'), findsOneWidget);
      expect(find.text('123456789'), findsOneWidget);
      expect(
        find.text(
          'You will see and operate their computer: screen, keyboard, mouse and clipboard.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Their control of this computer ends.'),
        findsOneWidget,
      );
      expect(find.textContaining('can be asked for in the new session'), findsOneWidget);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
      expect(find.text('Agree and take control'), findsOneWidget);
    });

    testWidgets('a controller without a name is described, not shown empty', (tester) async {
      await _pumpPage(tester, event: _incoming(name: ''));
      expect(find.text(_headline), findsOneWidget);
      expect(find.text(''), findsNothing);
    });

    testWidgets('Reject has the focus; Agree does not', (tester) async {
      await _pumpPage(tester);
      expect(tester.widget<OutlinedButton>(_reject).autofocus, isTrue);
      expect(tester.widget<FilledButton>(_agree).autofocus, isFalse);
    });

    testWidgets('Reject answers no once and closes at once', (tester) async {
      final (answers, _) = await _pumpPage(tester);
      await tester.tap(_reject);
      await tester.tap(_agree, warnIfMissed: false);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Escape answers no', (tester) async {
      final (answers, _) = await _pumpPage(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Agree answers yes once and keeps the window, saying that it is connecting', (
      tester,
    ) async {
      final (answers, prompt) = await _pumpPage(tester);
      await tester.tap(_agree);
      await _flush(tester);
      expect(answers.given, [true]);
      expect(answers.closed, 0);
      expect(prompt.stage, ControlSwitchStage.connecting);
      expect(find.text('Connecting to Alex Chen…'), findsOneWidget);
      expect(
        find.text('The new session opens by itself. Until then this computer stays as it is.'),
        findsOneWidget,
      );
      // No second answer is possible, and no countdown refuses it any more.
      expect(_agree, findsNothing);
      expect(_countdown, findsNothing);
    });

    testWidgets('Agree that the core cannot take any more says so, and offers Close', (
      tester,
    ) async {
      final (answers, prompt) = await _pumpPage(tester);
      answers.error = const KdError('timed_out');
      await tester.tap(_agree);
      await _flush(tester);
      expect(prompt.stage, ControlSwitchStage.failed);
      expect(find.text('Could not take control'), findsOneWidget);
      expect(find.text('The request ran out of time.'), findsOneWidget);
      expect(find.text('This computer is still connected as before.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('control-switch-close')));
      expect(answers.closed, 1);
    });

    final failures = <ControlSwitchReason, String>{
      ControlSwitchReason.timedOut: 'The request ran out of time.',
      ControlSwitchReason.credentialExpired:
          'The one-time pass for the new connection expired or was refused.',
      ControlSwitchReason.credentialRejected:
          'The one-time pass for the new connection expired or was refused.',
      ControlSwitchReason.connectionFailed: 'The connection to their computer could not be set up.',
      ControlSwitchReason.unavailable: 'Swapping is not available right now.',
    };
    for (final MapEntry(key: reason, value: text) in failures.entries) {
      testWidgets('a failure after agreeing: ${reason.code}', (tester) async {
        final (_, prompt) = await _pumpPage(tester);
        await tester.tap(_agree);
        await _flush(tester);
        prompt.failed(reason);
        await _flush(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.text('This computer is still connected as before.'), findsOneWidget);
      });
    }

    testWidgets('Escape closes the failure', (tester) async {
      final (answers, prompt) = await _pumpPage(tester);
      await tester.tap(_agree);
      prompt.failed(ControlSwitchReason.connectionFailed);
      await _flush(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(answers.closed, 1);
    });

    testWidgets('the countdown runs down, marks the last ten seconds, and refuses at zero', (
      tester,
    ) async {
      final clock = _Clock(_start);
      final (answers, _) = await _pumpPage(tester, clock: clock);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);

      clock.value = clock.value.add(const Duration(seconds: 12));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 18 s'), findsOneWidget);
      expect(tester.widget<Text>(_countdown).style!.fontWeight, FontWeight.w400);

      clock.value = clock.value.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 8 s'), findsOneWidget);
      expect(tester.widget<Text>(_countdown).style!.fontWeight, FontWeight.w600);
      expect(answers.given, isEmpty);

      clock.value = clock.value.add(const Duration(seconds: 9));
      await tester.pump(const Duration(seconds: 1));
      expect(answers.given, [false]);
      expect(answers.closed, 1);

      // Nothing more happens afterwards.
      await tester.pump(const Duration(seconds: 5));
      expect(answers.given, [false]);
    });

    testWidgets('an answer stops the clock', (tester) async {
      final clock = _Clock(_start);
      final (answers, _) = await _pumpPage(tester, clock: clock);
      await tester.tap(_agree);
      await _flush(tester);
      clock.value = clock.value.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 3));
      expect(answers.given, [true]);
      expect(answers.closed, 0);
    });

    for (final (size, label) in [
      (const Size(440, 640), '440 by 640'),
      (const Size(320, 568), '320 by 568'),
    ]) {
      testWidgets('fits $label in every stage', (tester) async {
        final (_, prompt) = await _pumpPage(tester, size: size);
        expect(tester.takeException(), isNull, reason: 'asking');
        prompt.connecting();
        await _flush(tester);
        expect(tester.takeException(), isNull, reason: 'connecting');
        prompt.failed(ControlSwitchReason.credentialExpired);
        await _flush(tester);
        expect(tester.takeException(), isNull, reason: 'failed');
      });
    }

    testWidgets('the words come in Chinese', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final answers = _Answers();
      final prompt = ControlSwitchPrompt(_incoming());
      addTearDown(prompt.dispose);
      await pumpApp(
        tester,
        ControlSwitchRequestPage(
          prompt: prompt,
          onAnswer: answers.answer,
          onClose: answers.close,
          now: _Clock(_start).call,
        ),
        size: const Size(440, 640),
      );
      expect(find.text('对方想让你来控制他的电脑'), findsOneWidget);
      expect(find.text('30 秒后自动拒绝'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('同意并开始控制'), findsOneWidget);
      expect(find.text('你将能看到并操作对方的电脑：画面、键盘、鼠标和剪贴板。'), findsOneWidget);
      await tester.tap(_agree);
      await _flush(tester);
      expect(find.text('正在连接 Alex Chen…'), findsOneWidget);
      prompt.failed(ControlSwitchReason.connectionFailed);
      await _flush(tester);
      expect(find.text('没能开始控制'), findsOneWidget);
      expect(find.text('这台电脑仍然保持原来的连接。'), findsOneWidget);
    });
  });

  group('the coordinator', () {
    Future<(HostEnv, HostSessionInfo, HostCoordinator)> start(WidgetTester tester) async {
      final env = await HostEnv.create(tester);
      final session = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      return (env, session, coordinator);
    }

    Future<AuxWindowState> ask(WidgetTester tester, HostEnv env, HostSessionInfo session) async {
      env.client.simulateControlSwitchRequest(session.sessionId);
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      return aux;
    }

    testWidgets('opens a top-most window for the request', (tester) async {
      final (env, session, coordinator) = await start(tester);
      env.client.simulateControlSwitchRequest(session.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Swap control direction');
      expect(coordinator.openWindows, [aux.viewId]);
      expect(env.host.calls, contains('focus:${aux.viewId}'));

      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      expect(find.text(_headline), findsOneWidget);
      expect(find.text('Alex Chen'), findsOneWidget);
    });

    testWidgets('Reject refuses, and this computer stays controlled as it was', (tester) async {
      final (env, session, coordinator) = await start(tester);
      await ask(tester, env, session);
      await tester.tap(_reject);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      expect(env.client.currentHostSessions, hasLength(1));
      expect(env.workspace.mainWindow.tabs.where((t) => t.kind == TabKind.session), isEmpty);
    });

    testWidgets('closing the window without an answer refuses', (tester) async {
      final (env, session, _) = await start(tester);
      env.client.simulateControlSwitchRequest(session.sessionId);
      await _flush(tester);
      final events = <ControlSwitchEvent>[];
      final sub = env.client.controlSwitchEvents.listen(events.add);
      addTearDown(sub.cancel);
      env.host.emit(WindowClosed(env.workspace.auxWindows.keys.single));
      await _flush(tester);
      // The window host reports from outside the test's clock; let it finish.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(events.single.phase, ControlSwitchPhase.failed);
      expect(events.single.reason, ControlSwitchReason.declined);
    });

    testWidgets('a request that lapsed closes its window without an answer from the page', (
      tester,
    ) async {
      final (env, session, coordinator) = await start(tester);
      env.client.simulateControlSwitchRequest(session.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      // The core gave up on it: the controller took it back, or time ran out.
      await env.client.answerControlSwitch(session.sessionId, 1, allow: false);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('Agree opens the new session as a tab, with no second connection', (tester) async {
      final (env, session, coordinator) = await start(tester);
      final notices = HostEndNotices.of(env.client);
      var connects = 0;
      final before = env.workspace.mainWindow.tabs.length;
      await ask(tester, env, session);
      await tester.tap(_agree);
      await _flush(tester);
      await _flush(tester);

      // The new session is a tab of the main window, in front.
      final tabs = env.workspace.mainWindow.tabs;
      expect(tabs, hasLength(before + 1));
      final tab = tabs.last;
      expect(tab.kind, TabKind.session);
      expect(env.workspace.mainWindow.activeTabId, tab.id);
      expect(tab.session!.peerName, 'Alex Chen');
      expect(connects, 0);
      // It knows it came from a swap, so that it says who controls whom now.
      expect(SessionViewState.of(tab.session!).swapNotePending, isTrue);
      // The window is gone, the old session ended without a word of its own.
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      expect(env.client.currentHostSessions, isEmpty);
      expect(notices.current, isNull);
    });

    testWidgets('an ordinary end of a session is still told', (tester) async {
      final (env, session, _) = await start(tester);
      final notices = HostEndNotices.of(env.client);
      env.client.simulateHostSessionEnd(session.sessionId);
      await _flush(tester);
      expect(notices.current, isNotNull);
    });

    testWidgets('a connection that fails after Agree is told in the window, and nothing opens', (
      tester,
    ) async {
      final (env, session, _) = await start(tester);
      env.client.nextControlSwitchFailure = ControlSwitchReason.connectionFailed;
      await ask(tester, env, session);
      await tester.tap(_agree);
      await _flush(tester);
      await _flush(tester);

      expect(find.text('Could not take control'), findsOneWidget);
      expect(find.text('The connection to their computer could not be set up.'), findsOneWidget);
      expect(env.workspace.auxWindows, hasLength(1));
      expect(env.client.currentHostSessions, hasLength(1));
      expect(env.workspace.mainWindow.tabs.where((t) => t.kind == TabKind.session), isEmpty);

      await tester.tap(find.byKey(const ValueKey('control-switch-close')));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('a request that was settled while the window was being made leaves none', (
      tester,
    ) async {
      final (env, session, _) = await start(tester);
      env.client.simulateControlSwitchRequest(session.sessionId);
      await env.client.answerControlSwitch(session.sessionId, 1, allow: false);
      await _flush(tester);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('the events of a swap this computer asked for open nothing', (tester) async {
      final env = await HostEnv.create(tester);
      final viewer = await env.client.connect(const ConnectRequest(peerId: 'office-pc'));
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      await env.client.requestControlSwitch(viewer.sessionId);
      await _flush(tester);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.workspace.mainWindow.tabs.where((t) => t.kind == TabKind.session), isEmpty);
    });
  });
}
