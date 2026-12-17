import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/kd_app.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '_cast_fakes.dart';
import '_second_fakes.dart';

/// Client, settings and workspace of a test of casting, installed as the process-wide
/// instances. [cast] is the casting the test drives; with none, the client's own mock casting
/// is in use (`client.mockCast`).
class NearbyEnv {
  NearbyEnv._(this.client, this.cast, this.second, this.settings, this.host, this.workspace);

  final MockKubeDeskClient client;
  final FakeCast? cast;

  /// The second screens the test drives, when it asked for them.
  final FakeSecondScreen? second;
  final SettingsController settings;
  final FakeWindowHost host;
  final Workspace workspace;

  static Future<NearbyEnv> create(
    WidgetTester tester, {
    FakeCast? cast,
    FakeSecondScreen? second,
    bool fake = true,
    MockOptions options = const MockOptions.test(
      initialSettings: AppSettings(serverAddress: 'https://example.com'),
    ),
  }) async {
    final driven = fake ? (cast ?? FakeCast()) : null;
    final client = driven == null && second == null
        ? MockKubeDeskClient(options: options)
        : FakeNearbyClient(fakeCast: driven, fakeSecond: second, options: options);
    KubeDeskClient.instance = client;
    await tester.runAsync(() => client.start(dataDir: '.'));
    final settings = SettingsController(client);
    SettingsController.instance = settings;
    await tester.runAsync(settings.load);
    final host = FakeWindowHost()
      ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    final workspace = Workspace(host: host);
    Workspace.instance = workspace;
    await tester.runAsync(workspace.init);
    HomeNavigation.reset();
    addTearDown(() => unawaited(client.dispose()));
    return NearbyEnv._(client, driven, second, settings, host, workspace);
  }

  Future<void> useChineseAndDark(WidgetTester tester) async {
    await settings.update(
      (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
    );
    await tester.pump();
  }
}

/// Pumps [child] in the real app theme and localisation, in a window of [size].
Future<void> pumpNearby(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1180, 860),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(KdApp(home: Scaffold(body: child)));
  await tester.pump();
  await tester.pump();
}

/// Lets what a stream reported reach the screen: the report is delivered while a frame is
/// pumped, and the widgets it changes are built by the next one.
Future<void> flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}
