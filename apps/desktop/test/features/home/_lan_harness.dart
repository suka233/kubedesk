import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '_harness.dart';

/// Spy client whose network discovery and wake-up can be held back or failed.
class LanTestClient extends SpyClient {
  LanTestClient({super.options});

  /// While set, a scan waits for it.
  Completer<void>? scanGate;
  KdError? scanError;

  /// While set, a wake-up waits for it.
  Completer<void>? wakeGate;
  KdError? wakeError;

  /// Every `connectLan` call: device ID, password, view-only, accepted new key.
  final List<(String, String?, bool, bool)> lanCalls = [];

  @override
  Future<RemoteSession> connectLan(
    LanDevice device, {
    String? password,
    bool viewOnly = false,
    bool acceptNewPeerKey = false,
  }) {
    lanCalls.add((device.id, password, viewOnly, acceptNewPeerKey));
    return super.connectLan(
      device,
      password: password,
      viewOnly: viewOnly,
      acceptNewPeerKey: acceptNewPeerKey,
    );
  }

  @override
  Future<List<LanDevice>> discoverLan() async {
    await scanGate?.future;
    final error = scanError;
    if (error != null) throw error;
    return super.discoverLan();
  }

  @override
  Future<void> wake(String deviceId) async {
    await wakeGate?.future;
    final error = wakeError;
    if (error != null) throw error;
    return super.wake(deviceId);
  }
}

/// A client without the assistance interfaces: only what the recent list and
/// the other cards read is implemented.
class BareClient implements KubeDeskClient {
  BareClient(this._recents);

  final List<RecentConnection> _recents;

  @override
  List<RecentConnection> get currentRecentConnections => _recents;
  @override
  Stream<List<RecentConnection>> get recentConnections => const Stream.empty();
  @override
  Future<void> removeRecentConnection(String peerId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Like `createEnv`, with a [LanTestClient] installed as the process-wide client.
Future<(TestEnv, LanTestClient)> createLanEnv(WidgetTester tester) async {
  final client = LanTestClient(
    options: const MockOptions.test(
      initialSettings: AppSettings(serverAddress: 'https://example.com'),
    ),
  );
  // The account card would list the same device names as the recent list.
  client.mockAccountDevices = const [];
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: '.'));
  client.setSystemPermissions(grantedPermissions);

  final sc = SettingsController(client);
  SettingsController.instance = sc;
  await tester.runAsync(sc.load);

  final host = FakeWindowHost()
    ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
  final ws = Workspace(host: host);
  Workspace.instance = ws;
  connectionWorkspaces[tester] = ws;
  await tester.runAsync(ws.init);

  HomeNavigation.reset();
  ConnectFlow.running.value = false;
  addTearDown(() => unawaited(client.dispose()));
  return (TestEnv(client: client, settings: sc, host: host, workspace: ws), client);
}
