import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';

/// Mock client that records connects and the lookups of the connect box, and can
/// answer a lookup by hand.
class LookupClient extends MockKubeDeskClient {
  LookupClient({super.options});

  final List<ConnectRequest> requests = [];

  /// Every text passed to `resolveConnectTarget`, in order.
  final List<String> lookups = [];

  /// When set, a lookup waits for the completer of its text instead of answering.
  final Map<String, Completer<List<ConnectCandidate>>> held = {};

  /// When set, the matching operation throws it instead of working.
  KdError? aliasError;
  KdError? pinError;

  @override
  Future<void> setRecentAlias(String peerId, String alias) {
    final error = aliasError;
    return error != null ? Future.error(error) : super.setRecentAlias(peerId, alias);
  }

  @override
  Future<void> setRecentPinned(String peerId, bool pinned) {
    final error = pinError;
    return error != null ? Future.error(error) : super.setRecentPinned(peerId, pinned);
  }

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) {
    requests.add(request);
    return super.connect(request, viewerName: viewerName);
  }

  @override
  Future<List<ConnectCandidate>> resolveConnectTarget(String text) {
    lookups.add(text);
    final hold = held[text];
    return hold != null ? hold.future : super.resolveConnectTarget(text);
  }
}

class ConnectEnv {
  ConnectEnv(this.client, this.settings, this.workspace);

  final LookupClient client;
  final SettingsController settings;
  final Workspace workspace;
}

/// Creates a signed-in mock client, settings and workspace and installs them
/// as the process-wide instances. The account lists no devices of its own, so
/// the recent list is the only source of names.
Future<ConnectEnv> createConnectEnv(
  WidgetTester tester, {
  String? account = MockAccounts.plain,
  AppSettings? settings,
}) async {
  final client = LookupClient(
    options: MockOptions.test(
      initialSettings: settings ?? const AppSettings(serverAddress: 'https://example.com'),
      initialAccount: account,
    ),
  );
  client.mockAccountDevices = const [];
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: '.'));
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  final sc = SettingsController(client);
  SettingsController.instance = sc;
  await tester.runAsync(sc.load);
  final host = FakeWindowHost()
    ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
  final ws = Workspace(host: host);
  Workspace.instance = ws;
  await tester.runAsync(ws.init);
  HomeNavigation.reset();
  ConnectFlow.running.value = false;
  addTearDown(() => unawaited(client.dispose()));
  return ConnectEnv(client, sc, ws);
}

/// Runs the debounce of the connect box and the lookup that follows.
Future<void> letLookupFinish(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}
