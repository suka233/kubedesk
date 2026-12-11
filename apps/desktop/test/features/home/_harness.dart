import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/kd_app.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';

final connectionWorkspaces = Expando<Workspace>();

/// Mock client that remembers every request and can hold `connect` back.
class SpyClient extends MockKubeDeskClient {
  SpyClient({super.options, super.maintenance});

  final List<ConnectRequest> requests = [];

  /// How often the interface asked the server to reconnect right now.
  int reconnects = 0;

  @override
  Future<void> reconnectServer() {
    reconnects++;
    return super.reconnectServer();
  }

  /// When set, `connect` waits for it after reporting the approval stage.
  Completer<void>? gate;

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) async {
    requests.add(request);
    final g = gate;
    if (g != null) {
      request.onStage?.call(SessionStateKind.waitingApproval);
      await g.future;
    }
    return super.connect(request, viewerName: viewerName);
  }
}

/// Everything a test of the home, connect or host features needs.
class TestEnv {
  TestEnv({
    required this.client,
    required this.settings,
    required this.host,
    required this.workspace,
  });

  final SpyClient client;
  final SettingsController settings;
  final FakeWindowHost host;
  final Workspace workspace;
}

const grantedPermissions = SystemPermissionStatus(
  applicable: true,
  screenRecording: true,
  accessibility: true,
);

/// Creates the client, settings and workspace of a test and installs them as
/// the process-wide instances.
Future<TestEnv> createEnv(
  WidgetTester tester, {
  AppSettings? settings,
  bool permissionsMissing = false,
  SpyClient Function(MockOptions options)? createClient,
}) async {
  final options = MockOptions.test(
    initialSettings: settings ?? const AppSettings(serverAddress: 'https://example.com'),
  );
  final client = createClient?.call(options) ?? SpyClient(options: options);
  // The account card would list the same device names as the recent list.
  client.mockAccountDevices = const [];
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: '.'));
  if (!permissionsMissing) client.setSystemPermissions(grantedPermissions);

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
  return TestEnv(client: client, settings: sc, host: host, workspace: ws);
}

/// Pumps [child] inside the real app shell (theme, localisation, settings).
Future<void> pumpApp(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1100, 720),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final workspace = connectionWorkspaces[tester];
  await tester.pumpWidget(
    KdApp(
      home: Scaffold(
        body: workspace == null
            ? child
            : ListenableBuilder(
                listenable: workspace,
                child: child,
                builder: (context, home) {
                  final tab = workspace.mainWindow.activeTab;
                  final connection = tab?.connection;
                  return Stack(
                    children: [
                      Offstage(
                        offstage: connection != null,
                        child: ExcludeFocus(excluding: connection != null, child: home!),
                      ),
                      if (connection != null)
                        SizedBox.expand(
                          child: ConnectionTabPage(
                            connection: connection,
                            onClose: () => unawaited(workspace.closeTab(tab!.id)),
                          ),
                        ),
                    ],
                  );
                },
              ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> setLanguage(WidgetTester tester, TestEnv env, LanguageSetting language) async {
  await env.settings.update((s) => s.copyWith(language: language));
  await tester.pump();
}

Future<void> setDark(WidgetTester tester, TestEnv env) async {
  await env.settings.update((s) => s.copyWith(theme: ThemeSetting.dark));
  await tester.pump();
}

/// Records what the platform clipboard receives.
List<String> captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
    call,
  ) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

/// Text of the one visible [TextField] with [hint].
Finder idField() => find.byType(TextField).first;

Future<void> typeId(WidgetTester tester, String id) async {
  await tester.enterText(idField(), id);
  await tester.pump();
}

/// Presses the keyboard "go" action in the focused text field.
Future<void> submitField(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.go);
  await tester.pump();
}

/// Lets the connect flow run to its next dialog or to completion.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

final Expando<TestGesture> _mouse = Expando<TestGesture>();

/// Moves a mouse pointer over [target] so hover-only controls show up. The
/// pointer stays for the rest of the test.
Future<void> hover(WidgetTester tester, Finder target) async {
  var g = _mouse[tester];
  if (g == null) {
    g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset.zero);
    addTearDown(g.removePointer);
    _mouse[tester] = g;
  }
  await g.moveTo(tester.getCenter(target));
  await tester.pump();
}

/// Lets a menu open or close (menus open one frame after the tap).
Future<void> settleMenu(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}
