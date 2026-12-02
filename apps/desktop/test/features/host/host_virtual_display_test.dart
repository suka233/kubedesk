import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

const _display = HostVirtualDisplay(id: 3, width: 2560, height: 1440);

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

HostPanelController _controller(HostEnv env) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

Finder _note(HostSessionInfo info) =>
    find.byKey(ValueKey('host-virtual-display-note-${info.sessionId}'));

Finder _remove(HostSessionInfo info) =>
    find.byKey(ValueKey('host-virtual-display-remove-${info.sessionId}'));

HostVirtualDisplay? _current(HostEnv env, HostSessionInfo info) =>
    env.client.currentHostSessions.firstWhere((s) => s.sessionId == info.sessionId).virtualDisplay;

void main() {
  group('the card in the main window', () {
    testWidgets('says nothing while the controller has no virtual display', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(_note(info), findsNothing);
      expect(find.textContaining('Virtual display in use'), findsNothing);
    });

    testWidgets('shows that it is in use, with its size, and who added it', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      expect(_note(info), findsOneWidget);
      expect(find.text('Virtual display in use 2560×1440'), findsOneWidget);
      expect(
        find.text(
          "Alex Chen added it. What happens on it cannot be seen on this computer's screens.",
        ),
        findsOneWidget,
      );
      expect(find.text('Remove'), findsOneWidget);
    });

    testWidgets('Remove takes it away, and the note goes', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      await tester.tap(_remove(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(_note(info), findsNothing);
    });

    testWidgets('a removal that fails says so and keeps the note', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      env.client.failNextVirtualDisplayRemoval = const KdError('virtual_display_not_found', 'x');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      await tester.tap(_remove(info));
      await _flush(tester);
      expect(find.text('The virtual display could not be removed. Try again.'), findsOneWidget);
      expect(_note(info), findsOneWidget);
      expect(_current(env, info), isNotNull);
      // The button is there again for another try.
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(_remove(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
    });

    testWidgets('goes when the controller loses the right to control', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(_note(info), findsOneWidget);
      await env.client.setHostPermissions(info.sessionId, {SessionPermission.view});
      await _flush(tester);
      expect(_note(info), findsNothing);
    });

    testWidgets('reads in Chinese and dark in a narrow window', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(320, 800));
      expect(find.text('虚拟显示器使用中 2560×1440'), findsOneWidget);
      expect(find.text('移除'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the slim bar', () {
    testWidgets('keeps one line about it for as long as it lasts, and the window grows by it', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      // The window is as tall as it will be once the note is there.
      const height =
          HostPanelController.collapsedHeight + HostPanelController.virtualDisplayBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, height));
      expect(_note(info), findsNothing);
      final id = c.viewId!;
      double windowHeight() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(windowHeight(), HostPanelController.collapsedHeight);
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      expect(c.size.height, height);
      expect(windowHeight(), height);
      expect(_note(info), findsOneWidget);
      expect(find.text('Virtual display in use 2560×1440 · Alex Chen'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Remove on the bar removes it and the window shrinks again', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_remove(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('a panel that was closed comes back when a virtual display appears', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.host.emit(WindowClosed(c.viewId!));
      await _flush(tester);
      expect(c.dismissed, isTrue);
      expect(c.viewId, isNull);
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      expect(c.dismissed, isFalse);
      expect(c.viewId, isNotNull);
    });
  });

  group('the expanded panel', () {
    testWidgets('shows the note, and the window is as tall as the note needs', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      final before = c.size.height;
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      expect(c.size.height, before + HostPanelController.virtualDisplayNoteHeight);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note(info), findsOneWidget);
      expect(find.text('Virtual display in use 2560×1440'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(_remove(info));
      await _flush(tester);
      await _flush(tester);
      expect(_note(info), findsNothing);
      expect(c.size.height, before);
    });

    testWidgets('every controller with a virtual display has a note of its own', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final one = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final two = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      env.client.simulateHostVirtualDisplay(one.sessionId, _display);
      env.client.simulateHostVirtualDisplay(
        two.sessionId,
        const HostVirtualDisplay(id: 4, width: 1920, height: 1080),
      );
      await _flush(tester);
      c.select(one.sessionId);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note(one), findsOneWidget);
      expect(_note(two), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reads in Chinese and dark without overflowing', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(info.sessionId, _display);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('虚拟显示器使用中 2560×1440 · Alex Chen'), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.toggleCollapsed();
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('虚拟显示器使用中 2560×1440'), findsOneWidget);
      expect(find.textContaining('Alex Chen 添加了这块虚拟显示器'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
