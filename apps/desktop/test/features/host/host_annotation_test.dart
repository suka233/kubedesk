import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

final _note = find.byKey(const ValueKey('host-annotation-note'));
final _clear = find.byKey(const ValueKey('host-annotation-clear'));
final _close = find.byKey(const ValueKey('host-annotation-close'));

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

AnnotationState _state(HostEnv env, HostSessionInfo info) =>
    env.client.currentHostSessions.firstWhere((s) => s.sessionId == info.sessionId).annotation!;

void main() {
  group('the slim bar', () {
    testWidgets('says nothing until somebody draws, then names them with two buttons', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      // The window is as tall as it will be once the note is there.
      const height = HostPanelController.collapsedHeight + HostPanelController.annotationBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, height));
      expect(_note, findsNothing);
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(c.size.height, height);
      expect(_note, findsOneWidget);
      expect(find.text('Alex Chen is annotating'), findsOneWidget);
      expect(find.text('Clear all'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Clear empties the whiteboard and the note goes, the controller can go on', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: Size(420, c.size.height),
      );
      await tester.tap(_clear);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      final after = _state(env, info);
      expect(after.active, isFalse);
      expect(after.available, isTrue);
      expect(after.closed, isFalse);
      // It can draw again, and the note comes back.
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(_note, findsOneWidget);
    });

    testWidgets('Close stops annotation for the connection, and the note goes', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_close);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      final after = _state(env, info);
      expect(after.closed, isTrue);
      expect(after.available, isFalse);
    });

    testWidgets('the window grows by one line and shrinks again', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(height(), HostPanelController.collapsedHeight);
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(
        height(),
        HostPanelController.collapsedHeight + HostPanelController.annotationBarExtra,
      );
      await env.client.hostAnnotation!.clearHostAnnotations();
      await _flush(tester);
      expect(height(), HostPanelController.collapsedHeight);
    });

    testWidgets('a controller that cannot annotate shows nothing', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(
        sessionPermissions: {SessionPermission.view, SessionPermission.input},
      );
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note, findsNothing);
      expect(c.annotatingSessions, isEmpty);
    });

    testWidgets('a failure is told, and the note stays', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      env.client.failNextHostAnnotation = const KdError('network', 'down');
      await tester.tap(_clear);
      await _flush(tester);
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(_note, findsOneWidget);
      // The buttons are ready again, for the next try.
      expect(tester.widget<OutlinedButton>(_clear).onPressed, isNotNull);
      expect(tester.widget<TextButton>(_close).onPressed, isNotNull);
    });
  });

  group('the expanded panel', () {
    testWidgets('shows who draws, what it means and the two buttons', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      c.toggleCollapsed();
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note, findsOneWidget);
      expect(find.text('Alex Chen is annotating'), findsOneWidget);
      expect(find.text('Their marks show on this screen. Clicks go through them.'), findsOneWidget);
      expect(find.text("Clear everyone's ink"), findsOneWidget);
      expect(find.text('Close annotation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the window is taller by the note', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      final plain = c.size.height;
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(c.size.height, plain + HostPanelController.annotationNoteHeight);
    });

    testWidgets('both buttons work from here too', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      c.toggleCollapsed();
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_clear);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(_state(env, info).available, isTrue);
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(_close);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(_state(env, info).closed, isTrue);
    });

    testWidgets('with several controllers it says so, and the buttons act on all of them', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final one = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final two = env.client.simulateHostSession(controllerName: 'Sam');
      env.client.simulateHostSession(controllerName: 'Kim');
      await _flush(tester);
      c.toggleCollapsed();
      env.client.simulateHostAnnotating(one.sessionId);
      env.client.simulateHostAnnotating(two.sessionId);
      await _flush(tester);
      // Whichever session is selected, it is told once.
      c.select(two.sessionId);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(_note, findsOneWidget);
      expect(find.text('Alex Chen and 1 more are annotating'), findsOneWidget);
      await tester.tap(_clear);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(env.client.currentHostSessions.every((s) => !s.annotation!.active), isTrue);
    });
  });

  group('the card in the main window', () {
    testWidgets('shows the note under the controller who draws, and not under the others', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final one = env.client.simulateHostSession(controllerName: 'Alex Chen');
      env.client.simulateHostSession(controllerName: 'Sam');
      env.client.simulateHostAnnotating(one.sessionId);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 900));
      expect(_note, findsOneWidget);
      expect(find.text('Alex Chen is annotating'), findsOneWidget);
      await tester.tap(_close);
      await _flush(tester);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(_state(env, one).closed, isTrue);
    });
  });

  group('layout', () {
    testWidgets('reads in Chinese and dark, in a narrow window, without overflowing', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      const bar = HostPanelController.collapsedHeight + HostPanelController.annotationBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, bar));
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(find.text('Alex Chen 正在批注'), findsOneWidget);
      expect(find.text('清空全部'), findsOneWidget);
      expect(find.text('关闭批注'), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.toggleCollapsed();
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('批注的笔迹显示在这块屏幕上，点击会穿过笔迹。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(320, 800));
      expect(_note, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long name and English still fit the slim bar', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(
        controllerName: 'A controller with a very long device name indeed',
      );
      await _flush(tester);
      const bar = HostPanelController.collapsedHeight + HostPanelController.annotationBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, bar));
      env.client.simulateHostAnnotating(info.sessionId);
      await _flush(tester);
      expect(_clear, findsOneWidget);
      expect(_close, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
