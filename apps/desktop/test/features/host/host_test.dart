import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '../home/_harness.dart';

/// Fake clock for the countdown.
class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

Finder _tile(String label) => find.ancestor(of: find.text(label), matching: find.byType(InkWell));

Future<MockIncomingRequest> _pumpRequest(
  WidgetTester tester,
  TestEnv env, {
  Set<Permission>? requested,
  _Clock? clock,
  VoidCallback? onClose,
  Size size = const Size(440, 660),
}) async {
  final request = env.client.simulateIncomingRequest(requested: requested);
  // Align the injected clock with the mock request's creation time.
  if (clock != null) clock.value = request.expiresAt.subtract(const Duration(seconds: 30));
  // A fresh tree, so a page of an earlier request in the same test is gone.
  await tester.pumpWidget(const SizedBox());
  await pumpApp(
    tester,
    IncomingRequestPage(
      request: request,
      onClose: onClose ?? () {},
      now: clock?.call ?? DateTime.now,
    ),
    size: size,
  );
  return request;
}

void main() {
  group('incoming request page', () {
    testWidgets('shows who asks, the fingerprint, the SAS and the permissions', (tester) async {
      final env = await createEnv(tester);
      final request = await _pumpRequest(tester, env);

      expect(find.text('Remote Laptop wants to control this computer'), findsOneWidget);
      expect(find.text(request.controllerId), findsOneWidget);
      expect(find.text(request.sas), findsOneWidget);
      expect(find.textContaining('5be1'), findsOneWidget);
      expect(
        find.text(
          'Check that the other person sees the same code. If it differs, reject the request.',
        ),
        findsOneWidget,
      );
      for (final label in ['View screen', 'Keyboard and mouse', 'Clipboard', 'File transfer']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('Audio'), findsNothing);
      expect(find.textContaining('Auto-rejects in'), findsOneWidget);
    });

    testWidgets('Allow passes the permissions that are switched on', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pumpRequest(tester, env, onClose: () => closed++);

      await tester.tap(_tile('Clipboard'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.pump();

      expect(request.approved, isTrue);
      expect(request.granted, {Permission.view, Permission.input, Permission.file});
      expect(closed, 1);
      expect(env.client.currentHostSessions.single.controllerName, 'Remote Laptop');
      expect(env.client.currentHostSessions.single.permissions, request.granted);
    });

    testWidgets('requested permissions outside the defaults start switched off', (tester) async {
      final env = await createEnv(tester);
      final request = await _pumpRequest(
        tester,
        env,
        requested: {Permission.view, Permission.input, Permission.audio, Permission.terminal},
      );
      expect(find.text('Audio'), findsOneWidget);
      expect(find.text('Terminal'), findsOneWidget);

      Switch switchOf(String label) =>
          tester.widget<Switch>(find.descendant(of: _tile(label), matching: find.byType(Switch)));
      expect(switchOf('Keyboard and mouse').value, isTrue);
      expect(switchOf('Audio').value, isFalse);
      expect(switchOf('Terminal').value, isFalse);

      await tester.tap(_tile('Audio'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.pump();
      expect(request.granted, {Permission.view, Permission.input, Permission.audio});
    });

    testWidgets('viewing is locked on', (tester) async {
      final env = await createEnv(tester);
      final request = await _pumpRequest(tester, env);
      final view = tester.widget<Switch>(
        find.descendant(of: _tile('View screen'), matching: find.byType(Switch)),
      );
      expect(view.value, isTrue);
      expect(view.onChanged, isNull);

      await tester.tap(_tile('View screen'), warnIfMissed: false);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.pump();
      expect(request.granted, contains(Permission.view));
    });

    testWidgets('a request that does not list viewing still grants it', (tester) async {
      final env = await createEnv(tester);
      final request = await _pumpRequest(tester, env, requested: {Permission.input});
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.pump();
      expect(request.granted, {Permission.view, Permission.input});
    });

    testWidgets('Reject and Escape refuse', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final first = await _pumpRequest(tester, env, onClose: () => closed++);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Reject'));
      await tester.pump();
      expect(first.approved, isFalse);
      expect(closed, 1);
      expect(env.client.currentHostSessions, isEmpty);

      final second = await _pumpRequest(tester, env, onClose: () => closed++);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(second.approved, isFalse);
      expect(closed, 2);
    });

    testWidgets('only the first answer counts', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pumpRequest(tester, env, onClose: () => closed++);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Reject'), warnIfMissed: false);
      await tester.pump();
      expect(request.approved, isTrue);
      expect(closed, 1);
    });

    testWidgets('the countdown ticks and rejects when it runs out', (tester) async {
      final env = await createEnv(tester);
      final clock = _Clock(DateTime.now());
      var closed = 0;
      final request = await _pumpRequest(tester, env, clock: clock, onClose: () => closed++);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);

      clock.value = clock.value.add(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 27 s'), findsOneWidget);
      expect(request.approved, isNull);

      clock.value = request.expiresAt.add(const Duration(milliseconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(request.approved, isFalse);
      expect(closed, 1);
    });

    testWidgets('in Chinese and dark the page fits its window', (tester) async {
      final env = await createEnv(tester);
      await env.settings.update(
        (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
      );
      await _pumpRequest(tester, env, requested: Permission.values.toSet());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Remote Laptop 请求控制这台电脑'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('允许'), findsOneWidget);
      expect(find.textContaining('秒后自动拒绝'), findsOneWidget);
    });
  });

  group('host coordinator', () {
    testWidgets('opens a window per request and closes it after the answer', (tester) async {
      final env = await createEnv(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final request = env.client.simulateIncomingRequest();
      await tester.pump();
      await tester.pump();
      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Incoming connection');
      expect(env.host.calls, contains('create:${aux.viewId}'));
      expect(coordinator.openWindows, [aux.viewId]);

      // Show the window content the way the multi-view root does.
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 660));
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.pump();
      await tester.pump();

      expect(request.approved, isTrue);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.calls, contains('close:${aux.viewId}'));
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('closing the window without an answer rejects the request', (tester) async {
      final env = await createEnv(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final request = env.client.simulateIncomingRequest();
      await tester.pump();
      await tester.pump();
      final id = env.workspace.auxWindows.keys.single;

      env.host.emit(WindowClosed(id));
      await tester.pump();
      await tester.pump();
      expect(request.approved, isFalse);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.client.currentHostSessions, isEmpty);
    });

    testWidgets('each request gets its own window', (tester) async {
      final env = await createEnv(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      env.client
        ..simulateIncomingRequest()
        ..simulateIncomingRequest(controllerName: 'Second');
      await tester.pump();
      await tester.pump();
      expect(env.workspace.auxWindows, hasLength(2));
    });

    testWidgets('a withdrawn request closes only its own window', (tester) async {
      final env = await createEnv(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      final first = env.client.simulateIncomingRequest();
      await tester.pump();
      await tester.pump();
      final firstView = env.workspace.auxWindows.keys.single;
      final second = env.client.simulateIncomingRequest(controllerName: 'Second');
      await tester.pump();
      await tester.pump();

      first.simulateWithdrawal();
      await tester.pump();
      expect(env.workspace.auxWindows.keys, isNot(contains(firstView)));
      expect(env.workspace.auxWindows, hasLength(1));
      expect(second.approved, isNull);
      await first.approve({Permission.view});
      expect(env.client.currentHostSessions, isEmpty);
    });

    testWidgets('a request is refused when no window can be opened', (tester) async {
      final env = await createEnv(tester);
      final failing = Workspace(host: _NoWindowsHost());
      await tester.runAsync(failing.init);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: failing,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      final request = env.client.simulateIncomingRequest();
      await tester.pump();
      await tester.pump();
      expect(request.approved, isFalse);
    });
  });

  group('host banner', () {
    testWidgets('appears with the first session, shows the time and disconnects', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HostBanner());
      expect(find.textContaining('is controlling this computer'), findsNothing);
      expect(find.text('Disconnect'), findsNothing);

      await env.client.simulateIncomingRequest(controllerName: 'Alice').approve({Permission.view});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Alice is controlling this computer'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsOneWidget);

      await tester.tap(find.text('Disconnect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(env.client.currentHostSessions, isEmpty);
      expect(find.textContaining('is controlling this computer'), findsNothing);
    });

    testWidgets('with several sessions a menu disconnects them one by one', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HostBanner());
      await env.client.simulateIncomingRequest(controllerName: 'Alice').approve({Permission.view});
      await env.client.simulateIncomingRequest(controllerName: 'Bob').approve({Permission.view});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Alice and 1 other are controlling this computer'), findsOneWidget);

      await tester.tap(find.text('Disconnect'));
      await settleMenu(tester);
      await tester.tap(find.text('Disconnect Bob'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(env.client.currentHostSessions.map((s) => s.controllerName), ['Alice']);
      expect(find.text('Alice is controlling this computer'), findsOneWidget);
    });

    testWidgets('does not take space or input while hidden', (tester) async {
      final env = await createEnv(tester);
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
      expect(env.client.currentHostSessions, isEmpty);
      expect(find.text('content'), findsOneWidget);
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final env = await createEnv(tester);
      await env.settings.update(
        (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
      );
      await pumpApp(tester, const HostBanner(), size: const Size(500, 200));
      await env.client.simulateIncomingRequest(controllerName: '小李').approve({Permission.view});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('小李 正在控制这台电脑'), findsOneWidget);
      expect(find.text('断开连接'), findsOneWidget);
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
