import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/shell/startup_gate.dart';
import 'package:kubedesk_desktop/windowing/title_bar.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

const _windows = WindowCapabilities(platform: 'windows', multiView: true);

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  Future<void> setUpWorkspace({WindowCapabilities caps = _windows}) async {
    host = FakeWindowHost(caps: caps)
      ..addWindow(0, const Rect.fromLTWH(0, 0, 1000, 600), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
    ws.openSession(TestSession('a', peerName: 'Office PC'));
  }

  /// What the system does with a click there, as the runner decides it.
  String? partAt(int viewId, Offset point) {
    final bar = host.titleBars[viewId]!;
    for (final MapEntry(key: button, value: area) in bar.buttons.entries) {
      if (area.contains(point)) return button.name;
    }
    if (bar.holes.any((area) => area.contains(point))) return 'view';
    return bar.captions.any((area) => area.contains(point)) ? 'caption' : null;
  }

  Color background(WidgetTester tester, TitleBarButton button) =>
      tester.widget<ColoredBox>(find.byKey(ValueKey('window-button-${button.name}'))).color;

  group('the one row of a window on Windows', () {
    testWidgets('has the tabs and the window buttons, and the rest moves the window', (
      tester,
    ) async {
      await setUpWorkspace();
      await pumpShell(
        tester,
        ws,
        ws.mainWindow,
        controlNoteBuilder: (_, _) => const SizedBox(width: 80, height: 24),
      );
      // The tabs start at the very top: there is no caption of the system above them.
      expect(tester.getCenter(find.text('Office PC')).dy, 20);
      expect(partAt(0, tester.getCenter(find.text('Home'))), 'view');
      expect(partAt(0, tester.getCenter(find.text('Office PC'))), 'view');
      // Above a tab, between the tabs and the rest, and at the edge of the note.
      expect(partAt(0, Offset(tester.getCenter(find.text('Home')).dx, 2)), 'caption');
      expect(partAt(0, const Offset(600, 20)), 'caption');
      expect(partAt(0, const Offset(1000 - 138 - 40, 20)), 'view');
      // Each button is 46 wide and as high as the row, up to the corner of the window.
      expect(partAt(0, const Offset(1000 - 137, 1)), 'minimize');
      expect(partAt(0, const Offset(1000 - 91, 20)), 'maximize');
      expect(partAt(0, const Offset(999, 0)), 'close');
      // The page below is not a part of it.
      expect(partAt(0, const Offset(600, 60)), isNull);
    });

    testWidgets('leaves room to move the window by when it is full of tabs', (tester) async {
      await setUpWorkspace();
      for (var i = 0; i < 20; i++) {
        ws.openSession(TestSession('$i', peerName: 'PC $i'));
      }
      await pumpShell(tester, ws, ws.mainWindow, size: const Size(640, 420));
      expect(partAt(0, const Offset(640 - 138 - 20, 20)), 'caption');
    });

    testWidgets('is told in the pixels of the screen, and again when it changes', (tester) async {
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow);
      tester.view.devicePixelRatio = 1.5;
      tester.view.physicalSize = const Size(1500, 900);
      await tester.pump();
      final close = host.titleBars[0]!.buttons[TitleBarButton.close]!;
      expect(close, const Rect.fromLTRB(1500 - 69, 0, 1500, 59));

      final before = host.titleBars[0]!.holes;
      ws.openSession(TestSession('b', peerName: 'Build server'));
      await tester.pump();
      await tester.pump();
      expect(host.titleBars[0]!.holes, isNot(before));
    });

    testWidgets('is gone in full screen, and back after it', (tester) async {
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow);
      ws.mainWindow.fullscreen.value = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(host.titleBars[0], const TitleBarLayout());
      expect(find.byType(WindowButtons), findsNothing);
      ws.mainWindow.fullscreen.value = false;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(partAt(0, const Offset(999, 0)), 'close');
    });

    testWidgets('is next to the tabs when they are at the side', (tester) async {
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow, position: TabBarPosition.left);
      expect(partAt(0, tester.getCenter(find.text('Home'))), 'view');
      expect(partAt(0, const Offset(100, 500)), 'caption');
      expect(partAt(0, const Offset(500, 16)), 'caption');
      expect(partAt(0, const Offset(999, 0)), 'close');
      expect(tester.getTopLeft(find.byType(WindowButtons)).dy, 0);
      expect(tester.getSize(find.byType(WindowButtons)), const Size(138, 32));
      expect(partAt(0, const Offset(500, 40)), isNull);
    });

    testWidgets('has the name of the app where a window is one app', (tester) async {
      await setUpWorkspace();
      final app = TestSession('app');
      ws.openSession(app);
      await ws.openAppViewWindow(app, title: 'Calculator', onClose: () {});
      final window = ws.windowOfTab(Workspace.appViewTabId(app))!;
      await pumpShell(tester, ws, window, size: const Size(720, 480));
      expect(partAt(window.viewId, tester.getCenter(find.text('Calculator'))), 'caption');
      expect(partAt(window.viewId, const Offset(719, 0)), 'close');
    });

    for (final caps in [
      macChrome,
      const WindowCapabilities(platform: 'linux', multiView: true),
    ]) {
      testWidgets('is only there: ${caps.platform} has the buttons of the system', (tester) async {
        await setUpWorkspace(caps: caps);
        for (final position in TabBarPosition.values) {
          await pumpShell(tester, ws, ws.mainWindow, position: position);
          expect(find.byType(WindowButtons), findsNothing);
          expect(host.titleBars, isEmpty);
        }
      });
    }
  });

  group('the window buttons', () {
    testWidgets('follow the pointer, which only the system sees', (tester) async {
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow);
      Color colour(TitleBarButton button) => background(tester, button);
      expect(colour(TitleBarButton.close), Colors.transparent);

      host.emit(const TitleBarButtonChanged(0, TitleBarButton.close));
      await tester.pump();
      await tester.pump();
      expect(colour(TitleBarButton.close), const Color(0xFFC42B1C));
      expect(colour(TitleBarButton.maximize), Colors.transparent);

      host.emit(const TitleBarButtonChanged(0, TitleBarButton.maximize));
      await tester.pump();
      await tester.pump();
      final hover = colour(TitleBarButton.maximize);
      expect(hover, isNot(Colors.transparent));
      expect(colour(TitleBarButton.close), Colors.transparent);

      host.emit(const TitleBarButtonChanged(0, TitleBarButton.maximize, pressed: true));
      await tester.pump();
      await tester.pump();
      expect(colour(TitleBarButton.maximize), isNot(hover));

      // What happens in another window does not matter here.
      host.emit(const TitleBarButtonChanged(0, null));
      host.emit(const TitleBarButtonChanged(5, TitleBarButton.close));
      await tester.pump();
      await tester.pump();
      for (final button in TitleBarButton.values) {
        expect(colour(button), Colors.transparent);
      }
    });

    testWidgets('invert under the pointer in high contrast', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        highContrast: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow);
      host.emit(const TitleBarButtonChanged(0, TitleBarButton.close));
      await tester.pump();
      await tester.pump();
      expect(background(tester, TitleBarButton.close), KdTokens.light.textPrimary);
    });

    testWidgets('are read out, and pressed by a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await setUpWorkspace();
      await pumpShell(tester, ws, ws.mainWindow);
      expect(find.bySemanticsLabel('Minimize window'), findsOneWidget);
      expect(find.bySemanticsLabel('Close window'), findsOneWidget);
      tester.semantics.tap(find.semantics.byLabel('Maximize window'));
      expect(host.calls, contains('maximize:0'));

      host.emit(const WindowStateChanged(0, RemoteAppWindowState.maximized));
      await tester.pump();
      await tester.pump();
      expect(find.bySemanticsLabel('Restore window size'), findsOneWidget);
      semantics.dispose();
    });
  });

  testWidgets('a window that could not start can still be moved and closed on Windows', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await setUpWorkspace();
    final client = MockKubeDeskClient(options: const MockOptions.test());
    KubeDeskClient.instance = client;
    SettingsController.instance = SettingsController(client);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(900, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      StartupGate(
        initial: Future<void>.error(StateError('no'))..ignore(),
        retry: () async {},
        ready: (_) => const ViewCollection(views: []),
      ),
      wrapWithView: false,
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('startup-retry')), findsOneWidget);
    expect(partAt(tester.view.viewId, const Offset(400, 10)), 'caption');
    expect(partAt(tester.view.viewId, const Offset(899, 0)), 'close');
    await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the runner gets whole pixels and answers how the window stands', (tester) async {
    const channel = MethodChannel('kubedesk/windows');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'setTitleBar' ? {'focused': false, 'maximized': true} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final native = NativeWindowHost();
    final state = await native.setTitleBar(
      3,
      const TitleBarLayout(
        captions: [Rect.fromLTRB(0, 0, 100, 40)],
        holes: [Rect.fromLTRB(8, 5, 60, 35)],
        buttons: {TitleBarButton.close: Rect.fromLTRB(54, 0, 100, 39)},
      ),
    );
    expect(state, (focused: false, maximized: true));
    expect(calls.single.arguments, {
      'viewId': 3,
      'captions': Int32List.fromList([0, 0, 100, 40]),
      'holes': Int32List.fromList([8, 5, 60, 35]),
      'close': Int32List.fromList([54, 0, 100, 39]),
    });

    final events = <WindowEvent>[];
    final sub = native.events.listen(events.add);
    addTearDown(sub.cancel);
    for (final button in ['maximize', null]) {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('titleBarButtonChanged', {'viewId': 3, 'button': button, 'pressed': true}),
        ),
        null,
      );
    }
    await tester.pump();
    expect(events.cast<TitleBarButtonChanged>().map((e) => e.button), [
      TitleBarButton.maximize,
      null,
    ]);
  });
}
