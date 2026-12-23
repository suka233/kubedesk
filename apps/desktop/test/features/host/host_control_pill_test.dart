import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/windowing/multi_view_app.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/pump.dart';
import '../../windowing/test_session.dart';
import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

final _pill = find.byKey(const ValueKey('host-pill'));

const _windows = WindowCapabilities(platform: 'windows', multiView: true);
const _linux = WindowCapabilities(platform: 'linux', multiView: true);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(_pill);
  await tester.pumpAndSettle();
}

/// The second line of a session in the details: the device and for how long.
String _since(WidgetTester tester, HostSessionInfo info) => tester
    .widget<Text>(find.byKey(ValueKey('host-pill-since-${info.sessionId}')))
    .textSpan!
    .toPlainText();

void main() {
  group('the pill', () {
    testWidgets('is there from the first session to the end of the last one', (tester) async {
      final env = await HostEnv.create(tester);
      await pumpApp(tester, const Center(child: HostControlPill()));
      expect(_pill, findsNothing);
      expect(tester.getSize(find.byType(HostControlPill)), Size.zero);

      final alice = env.client.simulateHostSession(controllerName: 'Alice');
      await tester.pump();
      await tester.pump();
      expect(find.text('Being controlled'), findsOneWidget);
      expect(find.byTooltip('Alice is controlling this computer'), findsOneWidget);

      final bob = env.client.simulateHostSession(controllerName: 'Bob');
      await tester.pump();
      await tester.pump();
      expect(find.text('Being controlled · 2'), findsOneWidget);
      expect(find.byTooltip('Alice and 1 other are controlling this computer'), findsOneWidget);

      env.client.simulateHostSessionEnd(alice.sessionId);
      env.client.simulateHostSessionEnd(bob.sessionId);
      await tester.pump();
      await tester.pump();
      expect(_pill, findsNothing);
    });

    testWidgets('stands still', (tester) async {
      final env = await HostEnv.create(tester);
      await pumpApp(tester, const Center(child: HostControlPill()));
      env.client.simulateHostSession();
      await tester.pumpAndSettle();
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
    });

    testWidgets('tells who, with what and for how long, and disconnects each by itself', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final alice = env.client.simulateHostSession(
        controllerName: 'Alice',
        controllerPlatform: DevicePlatform.android,
      );
      final bob = env.client.simulateHostSession(
        controllerName: 'Bob',
        controllerPlatform: DevicePlatform.macos,
      );
      ManualClock.install(alice.startedAt).offset = const Duration(hours: 21, minutes: 7);
      await pumpApp(tester, const Center(child: HostControlPill()));
      await _open(tester);

      expect(find.text('Alice'), findsOneWidget);
      expect(_since(tester, alice), 'Android  ·  Connected for 21 h 7 min');
      expect(find.text('Bob'), findsOneWidget);
      expect(_since(tester, bob), startsWith('macOS'));

      await tester.tap(find.byKey(ValueKey('host-pill-disconnect-${bob.sessionId}')));
      await tester.pumpAndSettle();
      expect(env.client.currentHostSessions.map((s) => s.controllerName), ['Alice']);
      expect(find.text('Bob'), findsNothing);
      expect(find.text('Being controlled'), findsOneWidget);
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final info = env.client.simulateHostSession(controllerName: '小李');
      env.client.simulateHostSession(controllerName: '小王');
      ManualClock.install(info.startedAt).offset = const Duration(hours: 21, minutes: 7);
      await pumpApp(tester, const Center(child: HostControlPill()));
      await _open(tester);
      expect(find.text('被控中 · 2 人'), findsOneWidget);
      expect(_since(tester, info), contains('已连接 21 小时 7 分'));
      expect(find.text('断开连接'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    for (final corner in [Alignment.topRight, Alignment.topLeft, Alignment.bottomLeft]) {
      testWidgets('its details stay clear of the window edge ($corner)', (tester) async {
        final env = await HostEnv.create(tester);
        final info = env.client.simulateHostSession();
        await pumpApp(
          tester,
          Align(
            alignment: corner,
            child: const Padding(padding: EdgeInsets.all(8), child: HostControlPill()),
          ),
          size: const Size(900, 600),
        );
        await _open(tester);
        final row = tester.getRect(find.byKey(ValueKey('host-pill-session-${info.sessionId}')));
        expect(row.left, greaterThanOrEqualTo(8));
        expect(row.right, lessThanOrEqualTo(892));
        expect(row.overlaps(tester.getRect(_pill)), isFalse);
      });
    }

    testWidgets('leads to the control window, also if that came later', (tester) async {
      final env = await HostEnv.create(tester);
      env.client.simulateHostSession();
      await pumpApp(tester, const Center(child: HostControlPill()));
      final coordinator = HostCoordinator(client: env.client, workspace: env.workspace)..start();
      addTearDown(coordinator.dispose);
      await _open(tester);
      expect(find.byKey(const ValueKey('host-pill-show-panel')), findsOneWidget);
    });

    testWidgets('its details fit in the smallest window', (tester) async {
      final env = await HostEnv.create(tester);
      for (var i = 0; i < 9; i++) {
        env.client.simulateHostSession(controllerName: 'A controller with quite a long name $i');
      }
      await pumpApp(tester, const Center(child: HostControlPill()), size: const Size(300, 200));
      await _open(tester);
      expect(find.text('A controller with quite a long name 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  // Being controlled has to be seen in whatever window the person here looks at.
  group('is in every kind of window', () {
    Future<HostEnv> env(WidgetTester tester, WindowCapabilities caps) async {
      final env = await HostEnv.create(tester, caps: caps);
      env.client.simulateHostSession();
      return env;
    }

    Future<void> show(
      WidgetTester tester,
      HostEnv env,
      WindowState window, {
      TabBarPosition position = TabBarPosition.top,
    }) async {
      await pumpShell(
        tester,
        env.workspace,
        window,
        position: position,
        controlNoteBuilder: (_, place) => HostControlPill(place: place),
      );
      // The hint about full screen goes away.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    }

    for (final caps in [_windows, macChrome, _linux]) {
      for (final position in TabBarPosition.values) {
        testWidgets('${caps.platform}, tabs at the ${position.name}', (tester) async {
          final e = await env(tester, caps);
          final window = e.workspace.mainWindow;
          await show(tester, e, window, position: position);
          expect(_pill.hitTestable(), findsOneWidget);

          // The strip is put away in full screen, and comes out at the edge.
          window.fullscreen.value = true;
          await tester.pump(const Duration(seconds: 5));
          await tester.pump(const Duration(seconds: 1));
          expect(_pill.hitTestable(), findsOneWidget);
          final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: const Offset(500, 300));
          await mouse.moveTo(position == TabBarPosition.top ? const Offset(500, 0) : Offset.zero);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          expect(_pill.hitTestable(), findsOneWidget);
          await mouse.removePointer();
          await tester.pump(const Duration(seconds: 5));
        });
      }

      testWidgets('${caps.platform}, a window of one app', (tester) async {
        final e = await env(tester, caps);
        final session = TestSession('a');
        e.workspace.openSession(session);
        await e.workspace.openAppViewWindow(session, title: 'Calculator', onClose: () {});
        final window = e.workspace.windowOfTab(Workspace.appViewTabId(session))!;
        await show(tester, e, window);
        expect(_pill.hitTestable(), findsOneWidget);
        window.fullscreen.value = true;
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(_pill.hitTestable(), findsOneWidget);
      });
    }

    testWidgets('a native window of an app, but not its menus', (tester) async {
      final e = await env(tester, macChrome);
      final previous = RemoteAppViewRegistry.instance;
      final registry = RemoteAppViewRegistry.instance = RemoteAppViewRegistry();
      addTearDown(() => RemoteAppViewRegistry.instance = previous);
      // The view of the test is not one of the tabbed windows.
      e.workspace.windows.clear();
      await tester.pumpWidget(
        MultiViewApp(
          workspace: e.workspace,
          controlNoteBuilder: (_, place) => HostControlPill(place: place),
        ),
        wrapWithView: false,
      );
      registry.register(tester.view.viewId, (_) => const Text('Calculator'));
      await tester.pumpAndSettle();
      expect(find.text('Calculator'), findsOneWidget);
      expect(_pill.hitTestable(), findsOneWidget);

      registry
        ..unregister(tester.view.viewId)
        ..register(tester.view.viewId, (_) => const Text('A menu'), popup: true);
      await tester.pumpAndSettle();
      expect(find.text('A menu'), findsOneWidget);
      expect(_pill, findsNothing);
      await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
    });
  });

  testWidgets('there is no control window to bring back where the client has none', (tester) async {
    final env = await HostEnv.create(tester);
    expect(HostPanelController.current, isNull);
    env.client.simulateHostSession();
    await pumpApp(tester, const Center(child: HostControlPill()));
    await _open(tester);
    expect(find.text('Disconnect'), findsOneWidget);
    expect(find.text('Show control window'), findsNothing);
  });
}
