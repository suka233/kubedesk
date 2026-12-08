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

const _shown = AppViewDisplay(
  id: 3,
  width: 1920,
  height: 1080,
  hiDpi: false,
  appName: 'Chrome',
);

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

Finder _note(HostSessionInfo info) => find.byKey(ValueKey('host-app-view-note-${info.sessionId}'));

Finder _end(HostSessionInfo info) => find.byKey(ValueKey('host-app-view-end-${info.sessionId}'));

AppViewDisplay? _current(HostEnv env, HostSessionInfo info) =>
    env.client.currentHostSessions.firstWhere((s) => s.sessionId == info.sessionId).appView;

void main() {
  group('the card in the main window', () {
    testWidgets('says nothing while the controller has no remote app', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(_note(info), findsNothing);
      expect(find.textContaining('Remote app in use'), findsNothing);
    });

    testWidgets('shows the app, its size and who uses it, and what happens to its windows', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      expect(_note(info), findsOneWidget);
      expect(find.text('Remote app in use: Chrome'), findsOneWidget);
      expect(
        find.text(
          'Alex Chen is using this app in a window of their own (1920×1080). Its windows were '
          'moved to a virtual screen and are put back when it ends.',
        ),
        findsOneWidget,
      );
      expect(find.text('End'), findsOneWidget);
    });

    testWidgets('follows the size when the screen is rebuilt', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      env.client.simulateHostAppView(
        info.sessionId,
        const AppViewDisplay(id: 8, width: 2560, height: 1440, hiDpi: true, appName: 'Chrome'),
      );
      await _flush(tester);
      expect(find.textContaining('(2560×1440)'), findsOneWidget);
      expect(find.textContaining('(1920×1080)'), findsNothing);
    });

    testWidgets('End ends it, and the note goes', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(_note(info), findsNothing);
    });

    testWidgets('an ending that fails says so and keeps the note', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
      env.client.failNextAppViewEnd = const KdError('closed', 'x');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      await tester.tap(_end(info));
      await _flush(tester);
      expect(find.text('The remote app could not be ended. Try again.'), findsOneWidget);
      expect(_note(info), findsOneWidget);
      expect(_current(env, info), isNotNull);
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
    });

    testWidgets('goes when the controller loses the right to control', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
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
      env.client.simulateHostAppView(info.sessionId, _shown);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(320, 800));
      expect(find.text('远程应用使用中：Chrome'), findsOneWidget);
      expect(find.textContaining('（1920×1080）'), findsOneWidget);
      expect(find.text('结束'), findsOneWidget);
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
      const height = HostPanelController.collapsedHeight + HostPanelController.appViewBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, height));
      expect(_note(info), findsNothing);
      final id = c.viewId!;
      double windowHeight() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(windowHeight(), HostPanelController.collapsedHeight);
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      expect(c.size.height, height);
      expect(windowHeight(), height);
      expect(_note(info), findsOneWidget);
      expect(find.text('Remote app in use: Chrome (1920×1080) · Alex Chen'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('End on the bar ends it and the window shrinks again', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('the expanded panel has the note, sized for it', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      final withNote = c.size.height;
      env.client.simulateHostAppView(info.sessionId, null);
      await _flush(tester);
      expect(withNote - c.size.height, HostPanelController.appViewNoteHeight);
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('Remote app in use: Chrome'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a panel that was closed comes back when a remote app starts', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.host.emit(WindowClosed(c.viewId!));
      await _flush(tester);
      expect(c.dismissed, isTrue);
      env.client.simulateHostAppView(info.sessionId, _shown);
      await _flush(tester);
      expect(c.dismissed, isFalse);
      expect(c.viewId, isNotNull);
    });
  });

  group('next to a screen that matches the window', () {
    testWidgets('both notes are there, and each ends its own', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(
        info.sessionId,
        const MatchedDisplay(id: 7, width: 1456, height: 940, hiDpi: true),
      );
      env.client.simulateHostAppView(info.sessionId, _shown);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 900));
      expect(find.text('Window matching in use 1456×940'), findsOneWidget);
      expect(find.text('Remote app in use: Chrome'), findsOneWidget);
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(find.text('Window matching in use 1456×940'), findsOneWidget);
    });
  });
}
