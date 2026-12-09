import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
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

  test('sends displacement, state changes, drag, activation and close', () async {
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add((call.method, call.arguments));
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final windows = RemoteAppWindows(NativeWindowHost());
    await windows.moveBy(26, const Offset(-11.5, 31));
    for (final state in RemoteAppWindowState.values) {
      await windows.setState(26, state);
    }
    await windows.startNativeDrag(26);
    await windows.activate(26);
    await windows.close(26);
    expect(calls.map((call) => call.$1), [
      'moveRemoteAppWindowBy',
      ...List.filled(4, 'setRemoteAppWindowState'),
      'startWindowDrag',
      'focusWindow',
      'closeWindow',
    ]);
    expect(calls.map((call) => call.$2), [
      {'viewId': 26, 'dx': -11.5, 'dy': 31.0},
      for (final state in ['normal', 'minimized', 'maximized', 'fullscreen'])
        {'viewId': 26, 'state': state},
      ...List.filled(3, {'viewId': 26}),
    ]);
  });

  test('parses combined updates, scale-only changes, state, focus and close', () async {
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
    for (final state in RemoteAppWindowState.values) {
      await send('windowStateChanged', {'viewId': 42, 'state': state.name});
    }
    await send('windowCloseRequested', {'viewId': 2});
    await send('windowCloseRequested', {'viewId': 42, 'remoteApp': true});
    await send('windowFocusChanged', {'viewId': 42, 'focused': false, 'remoteApp': true});
    await send('windowGeometryChanged', {'viewId': 42, 'x': 0, 'y': double.nan, 'width': -5});
    await send('windowGeometryChanged', {'x': 0, 'y': 0});
    await send('windowStateChanged', {'viewId': 42, 'state': 'unknown'});
    await Future<void>.delayed(Duration.zero);

    expect(events.map((event) => event.viewId), [42, 42, 42, 42, 99, 42, 42, 42, 42, 42, 42]);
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
      for (final state in RemoteAppWindowState.values)
        isA<RemoteAppWindowStateChanged>().having((e) => e.state, 'state', state),
      isA<RemoteAppWindowCloseRequested>(),
      isA<RemoteAppWindowActivated>().having((e) => e.active, 'active', false),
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
    host.emit(WindowCloseRequested(owner, remoteApp: true));
    expect((await closeRequest).viewId, owner);
    expect(host.remoteAppSpecs[owner], isNotNull);

    Widget builder(BuildContext context) => const SizedBox();
    workspace.registerRemoteAppView(owner, builder);
    workspace.registerRemoteAppView(popup, builder);
    expect(workspace.remoteAppViewBuilder(owner), builder);
    expect(workspace.remoteAppViewBuilder(popup), builder);
    await windows.activate(popup);
    await windows.moveBy(popup, const Offset(-7, 17));
    expect((await host.snapshot()).byViewId(popup)?.content.topLeft, const Offset(93, 47));
    expect(host.calls, isNot(contains('focus:$popup')));
    await windows.close(owner);
    await Future<void>.delayed(Duration.zero);
    expect(workspace.remoteAppViewBuilder(owner), isNull);
    expect(workspace.remoteAppViewBuilder(popup), isNull);
    expect(host.remoteAppSpecs, isEmpty);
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
    addTearDown(workspace.dispose);
    addTearDown(settings.dispose);
    await workspace.init();

    await tester.pumpWidget(MultiViewApp(workspace: workspace), wrapWithView: false);
    final id = tester.view.viewId;
    workspace.registerRemoteAppView(id + 1, (_) => const Text('Another view'));
    workspace.registerRemoteAppView(id, (_) => const Text('Remote window content'));
    await tester.pumpAndSettle();
    expect(find.text('Remote window content'), findsOneWidget);
    expect(find.text('Another view'), findsNothing);
    expect(find.byType(WindowShell), findsNothing);

    workspace.unregisterRemoteAppView(id);
    await tester.pump();
    expect(find.text('Remote window content'), findsNothing);
    await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
  });
}
