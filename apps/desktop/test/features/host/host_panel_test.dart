import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/labels.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

/// Height of the expanded panel of a session that has some permissions outside
/// what was approved (the mock's default one has), so it carries the note.
const double _expandedWithNote =
    HostPanelController.expandedHeight + HostPanelController.outsideNoteHeight;

HostPanelController _controller(HostEnv env, {Offset? Function(Size)? topLeftFor}) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: topLeftFor ?? (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> _pumpPage(
  WidgetTester tester,
  HostPanelController c, {
  Size size = const Size(
    420,
    HostPanelController.expandedHeight + HostPanelController.outsideNoteHeight,
  ),
}) async {
  await pumpApp(tester, HostPanelPage(controller: c), size: size);
}

Finder _chip(SessionPermission p) => find.byKey(ValueKey('host-permission-${p.name}'));

void main() {
  group('panel window', () {
    testWidgets('opens when the first session starts, quietly, at the given spot', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      expect(env.workspace.auxWindows, isEmpty);

      env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);

      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Remote control active');
      // Shown without taking the keyboard from what the controller is typing.
      expect(env.host.calls, contains('create:${aux.viewId}:quiet'));
      final window = env.host.windows.firstWhere((w) => w.viewId == aux.viewId);
      expect(window.frame.topLeft, const Offset(900, 60));
      // Always the same content size, whatever the platform frame adds.
      expect(window.content.size, const Size(HostPanelController.width, 60));
      expect(c.collapsed, isTrue);
    });

    testWidgets('a second session does not open a second window', (tester) async {
      final env = await HostEnv.create(tester);
      _controller(env).start();
      env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('expanding and collapsing resizes the window around its top edge', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;

      c.toggleCollapsed();
      await _flush(tester);
      expect(
        env.host.calls,
        contains(
          'resize:$id:${HostPanelController.width.round()}x'
          '${_expandedWithNote.round()}',
        ),
      );
      var w = env.host.windows.firstWhere((x) => x.viewId == id);
      expect(w.content.size.height, _expandedWithNote);
      expect(w.content.topLeft, const Offset(900, 60));

      c.toggleCollapsed();
      await _flush(tester);
      w = env.host.windows.firstWhere((x) => x.viewId == id);
      expect(w.content.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('several sessions make the expanded panel taller by the selector', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession();
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(height(), _expandedWithNote);

      final second = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      // A second controller also brings the line about who has the mouse.
      expect(
        height(),
        _expandedWithNote +
            HostPanelController.selectorHeight +
            HostPanelController.collaborationNoteHeight,
      );

      await env.client.disconnectHostSession(second.sessionId);
      await _flush(tester);
      expect(height(), _expandedWithNote);
    });

    testWidgets('closes when the last session ends and opens again for the next', (tester) async {
      final env = await HostEnv.create(tester);
      _controller(env).start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      final panelId = env.workspace.auxWindows.keys.single;
      // The main view can be off screen while this machine is being controlled.
      env.host.windows.removeWhere((window) => window.kind == WindowKind.main);
      expect(env.host.windows.single.viewId, panelId);

      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.windows, isEmpty);
      expect(env.host.calls, contains('close:$panelId'));
      expect(env.host.userClosedWindows, isEmpty);

      env.client.simulateHostSession();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('closing the window hides it for the session; show brings it back', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;

      // The close button of the window: nobody is disconnected.
      env.host.emit(WindowCloseRequested(id));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.userClosedWindows, [id]);
      expect(c.dismissed, isTrue);
      expect(env.client.currentHostSessions, hasLength(1));

      // A second session does not force it open again.
      env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);

      await c.show();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      expect(c.dismissed, isFalse);
    });

    testWidgets('a dismissed window is forgotten when the sessions end', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.host.emit(WindowCloseRequested(c.viewId!));
      await _flush(tester);
      expect(c.dismissed, isTrue);

      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      expect(c.dismissed, isFalse);
      env.client.simulateHostSession();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('a session that ends while the window is being made leaves no window', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      _controller(env).start();
      final info = env.client.simulateHostSession();
      // Ends in the same instant, before the window finished opening.
      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('by default it goes to the top-right corner of the screen', (tester) async {
      final env = await HostEnv.create(tester);
      final c = HostPanelController(client: env.client, workspace: env.workspace, l10n: _en)
        ..start();
      addTearDown(c.dispose);
      env.client.simulateHostSession();
      await _flush(tester);

      final display = ui.PlatformDispatcher.instance.displays.first;
      // The fake host reports Windows: screen units are physical pixels.
      final window = env.host.windows.firstWhere((w) => w.viewId == c.viewId);
      expect(window.frame.right, lessThan(display.size.width));
      expect(window.frame.left, greaterThan(display.size.width / 3));
      expect(window.frame.top, greaterThan(0));
    });

    testWidgets('the coordinator runs one by default and closes it on dispose', (tester) async {
      final env = await HostEnv.create(tester);
      final coordinator = HostCoordinator(client: env.client, workspace: env.workspace)..start();
      expect(coordinator.panel, isNotNull);
      expect(HostPanelController.current, same(coordinator.panel));

      env.client.simulateHostSession();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));

      unawaited(coordinator.dispose());
      await tester.pump();
      expect(env.workspace.auxWindows, isEmpty);
      expect(HostPanelController.current, isNull);
    });
  });

  group('panel content', () {
    testWidgets('the slim bar says who is in control and disconnects', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      c.start();
      await _pumpPage(tester, c, size: const Size(420, 60));

      expect(find.text('Alex Chen'), findsOneWidget);
      expect(find.textContaining('Controlling this computer'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d s$'), findRichText: true), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
      expect(_chip(SessionPermission.input), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Disconnect'));
      await _flush(tester);
      expect(env.client.currentHostSessions.where((s) => s.sessionId == info.sessionId), isEmpty);
    });

    testWidgets('expanded it shows the controller and one toggle per permission', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        permissions: const {Permission.view, Permission.input, Permission.audio},
      );
      c.start();
      await _pumpPage(tester, c);

      await tester.tap(find.byTooltip('Show what they can do'));
      await _flush(tester);

      expect(find.text('Alex Chen'), findsOneWidget);
      expect(find.textContaining(info.controllerId), findsOneWidget);
      expect(find.text('They can currently'), findsOneWidget);
      for (final p in sessionTogglePermissions) {
        expect(_chip(p), findsOneWidget, reason: p.name);
      }
      expect(find.text('Keyboard and mouse'), findsOneWidget);
      final n = info.sessionPermissions.length;
      expect(find.text('$n on · up to $n approved'), findsOneWidget);
      // What is off is struck through, so the state does not rest on colour.
      TextDecoration? decorationOf(String label) =>
          tester.widget<Text>(find.text(label)).style?.decoration;
      expect(decorationOf('Keyboard and mouse'), isNot(TextDecoration.lineThrough));
      expect(decorationOf('Read files'), TextDecoration.lineThrough);
      // The toggles are reported to assistive technology as toggles.
      expect(
        tester.getSemantics(_chip(SessionPermission.input)),
        isSemantics(hasToggledState: true, isToggled: true, label: 'Keyboard and mouse'),
      );
      expect(
        tester.getSemantics(_chip(SessionPermission.fileRead)),
        isSemantics(hasToggledState: true, isToggled: false, label: 'Read files'),
      );
    });

    testWidgets('switching one off goes through the bridge and the panel follows', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      await tester.tap(_chip(SessionPermission.input));
      await _flush(tester);
      await _flush(tester);

      expect(env.client.hostPermissionCalls, hasLength(1));
      final (id, granted) = env.client.hostPermissionCalls.single;
      expect(id, info.sessionId);
      expect(granted, isNot(contains(SessionPermission.input)));
      expect(granted, contains(SessionPermission.annotation));
      expect(find.text('8 on · up to 9 approved'), findsOneWidget);

      // And back on again, within what was approved.
      await tester.tap(_chip(SessionPermission.input));
      await _flush(tester);
      await _flush(tester);
      expect(env.client.hostPermissionCalls.last.$2, contains(SessionPermission.input));
      expect(find.text('9 on · up to 9 approved'), findsOneWidget);
    });

    testWidgets('while a change is in flight the toggles wait', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);
      final hold = Completer<void>();
      env.client.holdNextHostPermissions = hold;

      await tester.tap(_chip(SessionPermission.clipboardWrite));
      await _flush(tester);
      await tester.tap(_chip(SessionPermission.input));
      await _flush(tester);
      expect(env.client.hostPermissionCalls, hasLength(1));

      hold.complete();
      await _flush(tester);
      await _flush(tester);
      await tester.tap(_chip(SessionPermission.input));
      await _flush(tester);
      expect(env.client.hostPermissionCalls, hasLength(2));
    });

    testWidgets('what was never approved cannot be switched on and says why', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(permissions: const {Permission.view, Permission.input});
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      await tester.tap(_chip(SessionPermission.audio), warnIfMissed: false);
      await _flush(tester);
      expect(env.client.hostPermissionCalls, isEmpty);
      await tester.longPress(find.text('Audio'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('Not part of what you approved'), findsOneWidget);
    });

    testWidgets('a refused change explains itself and changes nothing', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);
      env.client.failNextHostPermissions = const KdError(KdErrorCode.permissionDenied);

      await tester.tap(_chip(SessionPermission.input));
      await _flush(tester);
      await _flush(tester);

      expect(find.text('Could not change this permission. Try again.'), findsOneWidget);
      expect(find.text('9 on · up to 9 approved'), findsOneWidget);
    });

    testWidgets('the Disconnect button of the panel ends the session', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);
      final window = c.viewId;
      expect(window, isNotNull);

      await tester.tap(find.byKey(const ValueKey('host-panel-disconnect')));
      await _flush(tester);
      expect(env.client.currentHostSessions, isEmpty);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('with several sessions each can be picked, edited and disconnected', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final a = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final b = env.client.simulateHostSession(controllerName: 'Sam Rivera');
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c, size: c.size);

      expect(find.text('Controlling this computer'), findsOneWidget);
      expect(find.byKey(ValueKey('host-panel-session-${a.sessionId}')), findsOneWidget);
      // The first one is shown; its toggles act on it.
      await tester.tap(_chip(SessionPermission.clipboardWrite));
      await _flush(tester);
      await _flush(tester);
      expect(env.client.hostPermissionCalls.last.$1, a.sessionId);

      await tester.tap(find.byKey(ValueKey('host-panel-session-${b.sessionId}')));
      await _flush(tester);
      await tester.tap(_chip(SessionPermission.clipboardWrite));
      await _flush(tester);
      await _flush(tester);
      expect(env.client.hostPermissionCalls.last.$1, b.sessionId);

      // The button names who it disconnects.
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect Sam Rivera'));
      await _flush(tester);
      expect(env.client.currentHostSessions.map((s) => s.sessionId), [a.sessionId]);
    });

    testWidgets('a missing system permission is said up front and can be fixed from here', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      env.client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: false),
      );
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      await _flush(tester);
      await _pumpPage(tester, c, size: const Size(420, 524));

      // The slim bar already says something is wrong.
      expect(find.text('System permission missing. Open for details.'), findsOneWidget);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((w) => w.viewId == id).content.height;
      expect(height(), HostPanelController.collapsedHeight);

      c.toggleCollapsed();
      await _flush(tester);
      expect(height(), _expandedWithNote + HostPanelController.permissionNoticeHeight);
      expect(find.textContaining('Accessibility is not allowed on this computer'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('host-panel-open-settings')));
      await _flush(tester);
      expect(env.client.lastOpenedSettingsPage, SystemPermission.accessibility);

      // Granted in the meantime: the notice and the extra height go away.
      env.client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
      );
      await _flush(tester);
      expect(find.textContaining('Accessibility is not allowed'), findsNothing);
      expect(height(), _expandedWithNote);
    });

    testWidgets('screen recording is named first when both are missing', (tester) async {
      final env = await HostEnv.create(tester);
      env.client.setSystemPermissions(const SystemPermissionStatus(applicable: true));
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c, size: const Size(420, 524));
      await _flush(tester);
      expect(find.textContaining('Screen recording is not allowed'), findsOneWidget);
      expect(find.textContaining('Accessibility is not allowed'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('host-panel-open-settings')));
      await _flush(tester);
      expect(env.client.lastOpenedSettingsPage, SystemPermission.screenRecording);
    });

    testWidgets('both sizes read well in Chinese and dark, also with large text', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = _controller(env);
      env.client.simulateHostSession(controllerName: '陈小明');
      env.client.simulateHostSession(controllerName: 'Sam Rivera');
      c.start();
      await _pumpPage(tester, c, size: c.size);
      expect(find.text('陈小明 +1'), findsOneWidget);
      expect(find.textContaining('正在控制这台电脑'), findsOneWidget);
      expect(find.text('断开连接'), findsOneWidget);
      expect(tester.takeException(), isNull);

      c.toggleCollapsed();
      await _pumpPage(tester, c, size: c.size);
      await tester.pump();
      expect(find.text('对方现在可以'), findsOneWidget);
      expect(find.text('键盘和鼠标'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the pill in the other windows', () {
    testWidgets('brings the panel back after it was closed', (tester) async {
      final env = await HostEnv.create(tester);
      final coordinator = HostCoordinator(client: env.client, workspace: env.workspace)..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const Center(child: HostControlPill()));
      env.client.simulateHostSession();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));

      env.host.emit(WindowCloseRequested(coordinator.panel!.viewId!));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);

      await tester.tap(find.byKey(const ValueKey('host-pill')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show control window'));
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });
  });
}
