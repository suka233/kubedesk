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

const _matched = MatchedDisplay(id: 7, width: 1456, height: 940, hiDpi: true);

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
    find.byKey(ValueKey('host-match-window-note-${info.sessionId}'));

Finder _end(HostSessionInfo info) =>
    find.byKey(ValueKey('host-match-window-end-${info.sessionId}'));

MatchedDisplay? _current(HostEnv env, HostSessionInfo info) =>
    env.client.currentHostSessions.firstWhere((s) => s.sessionId == info.sessionId).matchedDisplay;

void main() {
  group('the card in the main window', () {
    testWidgets('says nothing while the controller has no matched screen', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(_note(info), findsNothing);
      expect(find.textContaining('Window matching in use'), findsNothing);
    });

    testWidgets('shows that it is in use, with its size, who has it, and what happens to the '
        'windows here', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await _flush(tester);
      expect(_note(info), findsOneWidget);
      expect(find.text('Window matching in use 1456×940'), findsOneWidget);
      expect(
        find.text(
          'Alex Chen has this screen match their window. Your windows were moved to the '
          'virtual screen and are put back when it ends.',
        ),
        findsOneWidget,
      );
      expect(find.text('End'), findsOneWidget);
    });

    testWidgets('End ends it, and the note goes', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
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
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      env.client.failNextMatchWindowEnd = const KdError('closed', 'x');
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      await tester.tap(_end(info));
      await _flush(tester);
      expect(find.text('Window matching could not be ended. Try again.'), findsOneWidget);
      expect(_note(info), findsOneWidget);
      expect(_current(env, info), isNotNull);
      // The button is there again for another try.
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
    });

    testWidgets('goes when the controller loses the right to control', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(_note(info), findsOneWidget);
      await env.client.setHostPermissions(info.sessionId, {SessionPermission.view});
      await _flush(tester);
      expect(_note(info), findsNothing);
    });

    testWidgets('the note of a virtual display and this one can be there together', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostVirtualDisplay(
        info.sessionId,
        const HostVirtualDisplay(id: 3, width: 2560, height: 1440),
      );
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 900));
      expect(find.text('Virtual display in use 2560×1440'), findsOneWidget);
      expect(find.text('Window matching in use 1456×940'), findsOneWidget);
    });

    testWidgets('reads in Chinese and dark in a narrow window', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(320, 800));
      expect(find.text('画面匹配窗口使用中 1456×940'), findsOneWidget);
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
      const height = HostPanelController.collapsedHeight + HostPanelController.matchWindowBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, height));
      expect(_note(info), findsNothing);
      final id = c.viewId!;
      double windowHeight() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(windowHeight(), HostPanelController.collapsedHeight);
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await _flush(tester);
      expect(c.size.height, height);
      expect(windowHeight(), height);
      expect(_note(info), findsOneWidget);
      expect(find.text('Window matching in use 1456×940 · Alex Chen'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('End on the bar ends it and the window shrinks again', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_current(env, info), isNull);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('a panel that was closed comes back when a screen starts to match', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.host.emit(WindowClosed(c.viewId!));
      await _flush(tester);
      expect(c.dismissed, isTrue);
      expect(c.viewId, isNull);
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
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
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await _flush(tester);
      expect(c.size.height, before + HostPanelController.matchWindowNoteHeight);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note(info), findsOneWidget);
      expect(find.text('Window matching in use 1456×940'), findsOneWidget);
      expect(find.text('End'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(_end(info));
      await _flush(tester);
      await _flush(tester);
      expect(_note(info), findsNothing);
      expect(c.size.height, before);
    });

    testWidgets('reads in Chinese and dark without overflowing', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostMatchedDisplay(info.sessionId, _matched);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('画面匹配窗口使用中 1456×940 · Alex Chen'), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.toggleCollapsed();
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('画面匹配窗口使用中 1456×940'), findsOneWidget);
      expect(find.textContaining('Alex Chen 正让屏幕匹配自己的窗口'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
