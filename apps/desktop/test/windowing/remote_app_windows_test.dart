import 'package:flutter/material.dart' show Material, TextField;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/multi_view_app.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';

const _channel = MethodChannel('kubedesk/windows');
const _codec = StandardMethodCodec();
const _windowSpec = RemoteAppWindowSpec(
  role: RemoteAppWindowRole.window,
  title: 'Document',
  contentSizePx: Size(801, 603),
  cornerRadiusPx: 13,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('opens and updates native views with physical bounds and popup ownership', () async {
    final calls = <MethodCall>[];
    var nextId = 100;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'createWindow' ? {'viewId': nextId++} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final windows = RemoteAppWindows(NativeWindowHost());
    final png = Uint8List.fromList([137, 80, 78, 71]);

    final owner = await windows.open(_windowSpec);
    final popup = await windows.open(
      RemoteAppWindowSpec(
        role: RemoteAppWindowRole.popup,
        title: 'Menu',
        iconPng: png,
        contentSizePx: const Size(155, 85),
        screenPositionPx: const Offset(-355, -19),
        ownerViewId: owner,
      ),
    );
    await windows.update(
      owner,
      RemoteAppWindowSpec(
        role: RemoteAppWindowRole.window,
        title: 'Edited document',
        iconPng: png,
        contentSizePx: const Size(922, 644),
        screenPositionPx: const Offset(-1201, 600),
        cornerRadiusPx: 7.5,
      ),
    );
    expect((owner, popup), (100, 101));
    expect(calls.map((call) => call.method), [
      'createWindow',
      'createWindow',
      'updateRemoteAppWindow',
    ]);
    expect(
      calls[0].arguments,
      allOf(
        containsPair('kind', 'remoteApp'),
        containsPair('width', 801.0),
        containsPair('height', 603.0),
        containsPair('cornerRadiusPx', 13.0),
        containsPair('activate', true),
        isNot(contains('x')),
        isNot(contains('ownerViewId')),
      ),
    );
    expect(
      calls[1].arguments,
      allOf(
        containsPair('kind', 'remoteAppPopup'),
        containsPair('ownerViewId', owner),
        containsPair('x', -355.0),
        containsPair('y', -19.0),
        containsPair('png', png),
        containsPair('activate', false),
        containsPair('resizable', false),
      ),
    );
    expect(calls[2].arguments, {
      'viewId': owner,
      'kind': 'remoteApp',
      'title': 'Edited document',
      'png': png,
      'width': 922.0,
      'height': 644.0,
      'cornerRadiusPx': 7.5,
      'x': -1201.0,
      'y': 600.0,
    });
  });

  test('sends state changes, drag, activation and close', () async {
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add((call.method, call.arguments));
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final windows = RemoteAppWindows(NativeWindowHost());
    for (final state in RemoteAppWindowState.values) {
      await windows.setState(26, state);
    }
    await windows.startNativeDrag(26);
    await windows.activate(26);
    await windows.close(26);
    await windows.close(27, userInitiated: true);
    await windows.quitIfNoWindows();
    expect(calls.map((call) => call.$1), [
      ...List.filled(4, 'setRemoteAppWindowState'),
      'startWindowDrag',
      'focusWindow',
      'closeWindow',
      'closeWindow',
      'quitIfNoWindows',
    ]);
    expect(calls.map((call) => call.$2), [
      for (final state in ['normal', 'minimized', 'maximized', 'fullscreen'])
        {'viewId': 26, 'state': state},
      ...List.filled(3, {'viewId': 26}),
      {'viewId': 27, 'userInitiated': true},
      <String, Object>{},
    ]);
  });

  test('parses remote geometry, drag completion, state, focus and closure', () async {
    final host = NativeWindowHost();
    final windows = RemoteAppWindows(host);
    final events = <RemoteAppWindowEvent>[];
    final subscription = windows.events.listen(events.add);
    addTearDown(subscription.cancel);

    Future<void> send(String method, Object? args) => messenger.handlePlatformMessage(
      _channel.name,
      _codec.encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );

    await send('windowFocusChanged', {'viewId': 42, 'focused': true, 'remoteApp': true});
    await send('windowFocusChanged', {'viewId': 1, 'focused': false});
    await send('windowGeometryChanged', {
      'viewId': 42,
      'x': -999,
      'y': -50.0,
      'width': 701.0,
      'height': 517,
      'scale': 1.25,
    });
    await send('windowGeometryChanged', {'viewId': 42, 'width': 701, 'height': 517, 'scale': 2});
    await send('windowGeometryChanged', {'viewId': 99, 'x': 18, 'y': 7});
    await send('windowDragEnded', {'viewId': 99});
    await send('windowDragEnded', {'viewId': 'invalid'});
    for (final state in RemoteAppWindowState.values) {
      await send('windowStateChanged', {'viewId': 42, 'state': state.name});
    }
    await send('windowCloseRequested', {'viewId': 2});
    await send('windowCloseRequested', {'viewId': 42, 'remoteApp': true});
    await send('windowFocusChanged', {'viewId': 42, 'focused': false, 'remoteApp': true});
    await send('windowClosed', {'viewId': 2});
    await send('windowClosed', {'viewId': 42, 'remoteApp': true});
    await send('windowGeometryChanged', {'viewId': 42, 'x': 0, 'y': double.nan, 'width': -5});
    await send('windowGeometryChanged', {'x': 0, 'y': 0});
    await send('windowStateChanged', {'viewId': 42, 'state': 'unknown'});
    await Future<void>.delayed(Duration.zero);

    expect(events.map((event) => event.viewId), [
      42,
      42,
      42,
      42,
      99,
      99,
      42,
      42,
      42,
      42,
      42,
      42,
      42,
    ]);
    expect(events, [
      isA<RemoteAppWindowActivated>().having((e) => e.active, 'active', true),
      isA<RemoteAppWindowMoved>().having(
        (e) => e.screenPositionPx,
        'position',
        const Offset(-999, -50),
      ),
      isA<RemoteAppWindowResized>()
          .having((e) => e.contentSizePx, 'size', const Size(701, 517))
          .having((e) => e.scale, 'scale', 1.25),
      isA<RemoteAppWindowResized>().having((e) => e.scale, 'scale', 2),
      isA<RemoteAppWindowMoved>().having(
        (e) => e.screenPositionPx,
        'position',
        const Offset(18, 7),
      ),
      isA<RemoteAppWindowDragEnded>(),
      for (final state in RemoteAppWindowState.values)
        isA<RemoteAppWindowStateChanged>().having((e) => e.state, 'state', state),
      isA<RemoteAppWindowCloseRequested>(),
      isA<RemoteAppWindowActivated>().having((e) => e.active, 'active', false),
      isA<RemoteAppWindowClosed>(),
    ]);
  });

  test('the workspace leaves owned views open until their caller closes them', () async {
    final host = FakeWindowHost();
    final workspace = Workspace(host: host);
    addTearDown(workspace.dispose);
    await workspace.init();
    final windows = RemoteAppWindows(host);
    final owner = await windows.open(_windowSpec);
    final popup = await windows.open(
      RemoteAppWindowSpec(
        role: RemoteAppWindowRole.popup,
        title: 'Menu',
        ownerViewId: owner,
        screenPositionPx: const Offset(100, 30),
        contentSizePx: const Size(150, 40),
      ),
    );
    final closeRequest = windows.events.where((e) => e is RemoteAppWindowCloseRequested).first;
    host.closeRequested(owner);
    expect((await closeRequest).viewId, owner);
    expect(host.remoteAppSpecs[owner], isNotNull);
    expect(workspace.focusedWindow, same(workspace.mainWindow));

    host.emit(WindowFocusChanged(workspace.mainWindow.viewId, false));
    await Future<void>.delayed(Duration.zero);
    expect(workspace.focusedWindow, isNull);
    final focusEvents = <RemoteAppWindowActivated>[];
    final focusSubscription = windows.events.listen((event) {
      if (event is RemoteAppWindowActivated) focusEvents.add(event);
    });
    addTearDown(focusSubscription.cancel);
    await windows.activate(popup);
    await windows.update(
      popup,
      RemoteAppWindowSpec(
        role: RemoteAppWindowRole.popup,
        title: 'Menu',
        ownerViewId: owner,
        screenPositionPx: const Offset(93, 47),
        contentSizePx: const Size(150, 40),
      ),
    );
    expect((await host.snapshot()).byViewId(popup)?.content.topLeft, const Offset(93, 47));
    expect(host.remoteViewsOf(WindowKind.remoteAppPopup), [popup]);
    expect(focusEvents, isEmpty);
    await windows.close(owner);
    await Future<void>.delayed(Duration.zero);
    expect(host.remoteAppSpecs, isEmpty);
    expect(workspace.windows, [workspace.mainWindow]);
  });

  testWidgets('renders the registered content in its Flutter view without the tab shell', (
    tester,
  ) async {
    final workspace = Workspace(
      host: FakeWindowHost(
        caps: const WindowCapabilities(platform: 'macos', multiView: true, mainViewId: -1),
      ),
    );
    final client = MockKubeDeskClient(options: const MockOptions.test());
    final settings = SettingsController.instance = SettingsController(client);
    final previous = RemoteAppViewRegistry.instance;
    final registry = RemoteAppViewRegistry.instance = RemoteAppViewRegistry();
    addTearDown(() => RemoteAppViewRegistry.instance = previous);
    addTearDown(workspace.dispose);
    addTearDown(settings.dispose);
    await workspace.init();

    await tester.pumpWidget(MultiViewApp(workspace: workspace), wrapWithView: false);
    final id = tester.view.viewId;
    registry.register(id + 1, (_) => const Text('Another view'));
    registry.register(id, (_) => const Text('Remote window content'));
    await tester.pumpAndSettle();
    expect(find.text('Remote window content'), findsOneWidget);
    expect(find.text('Another view'), findsNothing);
    expect(find.byType(WindowShell), findsNothing);

    registry.unregister(id);
    await tester.pump();
    expect(find.text('Remote window content'), findsNothing);
    await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
  });

  testWidgets('clears the active text input before closing the native app view', (tester) async {
    final workspace = Workspace(
      host: FakeWindowHost(
        caps: const WindowCapabilities(platform: 'windows', multiView: true, mainViewId: -1),
      ),
    );
    final settings = SettingsController.instance = SettingsController(
      MockKubeDeskClient(options: const MockOptions.test()),
    );
    final previous = RemoteAppViewRegistry.instance;
    final registry = RemoteAppViewRegistry.instance = RemoteAppViewRegistry();
    addTearDown(() => RemoteAppViewRegistry.instance = previous);
    addTearDown(workspace.dispose);
    addTearDown(settings.dispose);
    await workspace.init();

    final calls = <String>[];
    for (final channel in [SystemChannels.textInput, _channel]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final id = tester.view.viewId;
    registry.register(id, (_) => const Material(child: TextField(autofocus: true)));
    await tester.pumpWidget(MultiViewApp(workspace: workspace), wrapWithView: false);
    await tester.pumpAndSettle();
    expect(calls, contains('TextInput.setClient'));

    calls.clear();
    registry.unregister(id);
    final closing = RemoteAppWindows(NativeWindowHost()).close(id);
    await tester.pump();
    await closing;
    expect(
      calls.where((name) => name == 'TextInput.clearClient' || name == 'closeWindow'),
      ['TextInput.clearClient', 'closeWindow'],
    );
    await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
  });
}
