import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kubedesk_desktop/features/session/app_shell/app_link_launcher.dart';
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../../../../flutter_packages/kd_bridge/test/native/_settings_api.dart';
import '../_harness.dart';
import '../app_windows/_seamless_harness.dart' show seamlessTest, settle;
import '_shell_harness.dart';

const _app = WorkspaceApp(
  id: 7,
  name: 'Example App',
  identifier: 'com.example.App',
  running: true,
  launchable: true,
);
const _display = {
  'app_view_id': 1,
  'id': 3,
  'width': 1280,
  'height': 800,
  'seamless': true,
};
const _main = {
  'window_id': 41,
  'kind': 'normal',
  'width_px': 680,
  'height_px': 512,
  'active': true,
  'stream_id': 4,
  'capture_width_px': 680,
  'capture_height_px': 512,
};
const _popup = {
  'window_id': 42,
  'parent_window_id': 41,
  'kind': 'popup',
  'width_px': 66,
  'height_px': 20,
  'stream_id': 4,
};

/// Feeds the real native client what the core emits, with no host or Flutter engine DLL.
class _AppViewApi extends FakeSettingsApi {
  _AppViewApi() {
    connectReply = const rust.SessionInfo(
      sessionId: 'native-session',
      peerId: 'example-mac',
      peerName: 'Example Mac',
      peerPlatform: 'macos',
      sas: '',
      textureId: 101,
      displays: [
        rust.DisplayInfo(id: 1, name: 'Screen', width: 1280, height: 800, scale: 1, primary: true),
      ],
      inputAllowed: true,
      passwordSaved: false,
      cursorFollow: false,
      macShortcutMapping: false,
      remoteInputMethod: false,
      permissions: ['view', 'input'],
      path: 'direct',
      workspaceCapabilities: [],
      supportsMultipleDisplays: true,
    );
  }

  final startReply = Completer<String>();
  final appStarts = <Map<String, dynamic>>[];
  final diagnostics = <String>[];

  void state({bool active = false}) => send('app_view', {
    'supported': true,
    'windows_supported': true,
    'multi_supported': true,
    'available': true,
    'views': {
      if (active) '1': {'display': _display},
    },
  });

  void windows(List<Map<String, Object>> windows) => send('app_view_windows', {
    'views': [
      {'app_view_id': 1, 'display_id': 3, 'windows': windows},
    ],
    'subscribed_display_ids': [4],
  });

  void displays() => events.add(
    rust.NativeEvent(
      kind: 'displays',
      sessionId: connectReply!.sessionId,
      operationId: '',
      text: '',
      peerId: '',
      permissions: const [],
      displays: [
        ...connectReply!.displays,
        const rust.DisplayInfo(
          id: 4,
          name: 'App stream',
          width: 680,
          height: 512,
          scale: 1,
          primary: false,
          kind: 6,
        ),
      ],
    ),
  );

  /// The first decoded frames, as the core reports them: a native session shows no
  /// picture, and has no loading screen over it, until then.
  void firstFrames() => events.add(
    rust.NativeEvent(
      kind: 'stats',
      sessionId: connectReply!.sessionId,
      operationId: '',
      text: '',
      peerId: '',
      permissions: const [],
      stats: const rust.StatsInfo(
        fps: 30,
        bitrateKbps: 4000,
        rttMs: 12,
        decodeMs: 2,
        codec: 'H264',
        submittedFrames: 30,
        conversionMs: 1,
        submitMs: 1,
      ),
    ),
  );

  void send(String kind, Map<String, Object> payload) =>
      emit(kind, jsonEncode(payload), sessionId: connectReply!.sessionId);

  @override
  Future<String> crateApiFeatureCall({required String sessionId, required String payload}) async {
    final request = jsonDecode(payload) as Map<String, dynamic>;
    switch (request['kind']) {
      case 'list_app_view_apps':
        return jsonEncode({
          'apps': [
            {'id': _app.id, 'name': _app.name, 'identifier': _app.identifier, 'running': true},
          ],
        });
      case 'start_app_view':
        appStarts.add(request);
        return startReply.future;
      case 'end_app_view':
        state();
    }
    return 'null';
  }

  @override
  void crateApiLogAppView({required String message}) => diagnostics.add(message);

  @override
  void crateApiLogViewerIme({required String message}) {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _AppViewApi api;
  late NativeKubeDeskClient client;

  setUp(() async {
    api = _AppViewApi()..install();
    addTearDown(api.dispose);
    final directory = await Directory.systemTemp.createTemp('native-app-view-');
    addTearDown(() => directory.delete(recursive: true));
    const texture = MethodChannel('kubedesk/texture');
    const maintenance = MethodChannel('kubedesk/maintenance');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      texture,
      (_) async => {
        'applicable': false,
        'screenRecording': true,
        'accessibility': true,
      },
    );
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(texture, null));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      maintenance,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(maintenance, null));
    client = NativeKubeDeskClient(serverAddress: '');
    addTearDown(client.dispose);
    await client.start(dataDir: directory.path);
  });

  Future<RemoteSession?> connect(WidgetTester tester) => tester.runAsync(() async {
    final session = await client.connect(ConnectRequest(peerId: api.connectReply!.peerId));
    api.state();
    await Future<void>.delayed(Duration.zero);
    return session;
  });

  Future<void> flushNativeEvents(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);
  }

  Future<void> firstWindow(WidgetTester tester, {required bool listBeforeReply}) async {
    expect(api.appStarts.single, containsPair('seamless', true));
    api.displays();
    api.state(active: true);
    api.send('display_textures', {
      'ids': [4],
      'textures': {'4': 104},
    });
    if (!listBeforeReply) {
      api.startReply.complete(jsonEncode(_display));
      await settle(tester);
    }
    // The host lists one top-level window first. The first frame is followed by
    // an updated inventory that adds a small child on the same stream.
    api.windows([_main]);
    await flushNativeEvents(tester);
    if (listBeforeReply) api.startReply.complete(jsonEncode(_display));
    await flushNativeEvents(tester);
  }

  seamlessTest('a forwarded app link opens without a desktop session tab', (tester) async {
    final rig = await ShellRig.create();
    final connected = Completer<RemoteSession?>();
    final launcher = AppLinkLauncher(
      shell: rig.shell,
      workspace: rig.workspace,
      client: client,
      l10n: english,
      connect: (_, _, _) => connected.future,
    )..listen(rig.desktop.openLinks);
    addTearDown(launcher.dispose);
    final link = buildAppLink(api.connectReply!.peerId, _app.identifier!);
    rig.desktop.openLink(link.toString());
    await settle(tester);
    connected.complete(await connect(tester));
    await settle(tester);
    await firstWindow(tester, listBeforeReply: true);
    await tester.pump(kAppWindowsFirstWait);
    await flushNativeEvents(tester);

    expect(launcher.failure?.code, isNull, reason: api.diagnostics.join('\n'));
    expect(rig.host.remoteAppSpecs, hasLength(1), reason: api.diagnostics.join('\n'));
    expect(rig.workspace.mainWindow.tabs.map((tab) => tab.kind), [TabKind.home]);
    final app = rig.shell.entryFor(api.connectReply!.peerId, _app.identifier!)!.appView;
    expect(app.appViewId, 1);
    expect(app.windows!.windows.single.info.streamId, 4);
    expect(app.session.displayAccess!.textureIdForDisplay(4), 104);
    api.windows([_main, _popup]);
    await flushNativeEvents(tester);
    expect(app.windows!.windows.single.children.single.windowId, 42);
    expect(rig.host.remoteAppSpecs, hasLength(1));
    expect(api.diagnostics, anyElement(contains('event=window_open')));
    expect(api.diagnostics.join('\n'), isNot(contains(_app.identifier!)));
  });

  seamlessTest('the connected session toolbar opens a window from the native inventory', (
    tester,
  ) async {
    final rig = await ShellRig.create();
    final session = (await connect(tester))!;
    await pumpSession(tester, SessionPage(session: session));
    api.firstFrames();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    SessionViewState.of(session).toolbarPinned = true;
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(SessionToolbar),
        matching: find.byIcon(Icons.desktop_windows_outlined),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-view-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('app-picker-row-${_app.id}')));
    await tester.pumpAndSettle();

    await firstWindow(tester, listBeforeReply: false);
    final app = SessionAppView.of(session, catalogId: _app.id)!;
    expect(app.windows!.windows.single.viewId, rig.host.remoteAppSpecs.keys.single);
    expect(app.phase, AppViewPhase.active);
  });
}
