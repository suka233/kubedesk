import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';

/// Mock client that records the host-side calls and can be told to fail them.
class HostSpyClient extends MockKubeDeskClient {
  HostSpyClient({super.options});

  final List<(String, Set<SessionPermission>)> hostPermissionCalls = [];
  KdError? failNextHostPermissions;

  /// When set, the next host-permission change waits for it before it is applied.
  Completer<void>? holdNextHostPermissions;
  KdError? failNextShare;
  KdError? failNextLanDiscovery;
  KdError? failNextEndElevation;
  KdError? failNextHostAnnotation;
  KdError? failNextVirtualDisplayRemoval;
  KdError? failNextMatchWindowEnd;
  KdError? failNextAppViewEnd;

  @override
  Future<void> setHostPermissions(String sessionId, Set<SessionPermission> permissions) async {
    hostPermissionCalls.add((sessionId, Set.of(permissions)));
    final hold = holdNextHostPermissions;
    if (hold != null) {
      holdNextHostPermissions = null;
      await hold.future;
    }
    final error = failNextHostPermissions;
    if (error != null) {
      failNextHostPermissions = null;
      throw error;
    }
    return super.setHostPermissions(sessionId, permissions);
  }

  @override
  Future<GuestShare> createGuestShare({
    required Set<SessionPermission> permissions,
    Duration ttl = const Duration(minutes: 5),
  }) async {
    final error = failNextShare;
    if (error != null) {
      failNextShare = null;
      throw error;
    }
    return super.createGuestShare(permissions: permissions, ttl: ttl);
  }

  @override
  Future<void> endElevation() async {
    final error = failNextEndElevation;
    if (error != null) {
      failNextEndElevation = null;
      throw error;
    }
    return super.endElevation();
  }

  @override
  Future<void> clearHostAnnotations() async {
    final error = failNextHostAnnotation;
    if (error != null) {
      failNextHostAnnotation = null;
      throw error;
    }
    return super.clearHostAnnotations();
  }

  @override
  Future<void> closeHostAnnotations() async {
    final error = failNextHostAnnotation;
    if (error != null) {
      failNextHostAnnotation = null;
      throw error;
    }
    return super.closeHostAnnotations();
  }

  @override
  Future<void> removeHostVirtualDisplay(String sessionId, int displayId) async {
    final error = failNextVirtualDisplayRemoval;
    if (error != null) {
      failNextVirtualDisplayRemoval = null;
      throw error;
    }
    return super.removeHostVirtualDisplay(sessionId, displayId);
  }

  @override
  Future<void> endHostMatchWindow(String sessionId) async {
    final error = failNextMatchWindowEnd;
    if (error != null) {
      failNextMatchWindowEnd = null;
      throw error;
    }
    return super.endHostMatchWindow(sessionId);
  }

  @override
  Future<void> endHostAppView(String sessionId) async {
    final error = failNextAppViewEnd;
    if (error != null) {
      failNextAppViewEnd = null;
      throw error;
    }
    return super.endHostAppView(sessionId);
  }

  @override
  Future<void> setLanDiscovery(bool enabled) async {
    final error = failNextLanDiscovery;
    if (error != null) {
      failNextLanDiscovery = null;
      throw error;
    }
    return super.setLanDiscovery(enabled);
  }
}

/// Client, settings and workspace of a host-side test, installed as the
/// process-wide instances.
class HostEnv {
  HostEnv._(this.client, this.settings, this.host, this.workspace);

  final HostSpyClient client;
  final SettingsController settings;
  final FakeWindowHost host;
  final Workspace workspace;

  /// A Windows computer that runs without being installed, so it can switch
  /// to administrator mode (and does when allowed).
  static const portableWindows = MockOptions.test(
    platform: DevicePlatform.windows,
    windowsPortableElevation: true,
    elevationOutcome: MockElevationOutcome.granted,
    initialSettings: AppSettings(serverAddress: 'https://example.com'),
  );

  /// With [spy] the test brings its own client, a subclass of [HostSpyClient].
  static Future<HostEnv> create(
    WidgetTester tester, {
    MockOptions? options,
    HostSpyClient? spy,
    WindowCapabilities? caps,
  }) async {
    final client =
        spy ??
        HostSpyClient(
          options:
              options ??
              const MockOptions.test(
                initialSettings: AppSettings(serverAddress: 'https://example.com'),
              ),
        );
    KubeDeskClient.instance = client;
    await tester.runAsync(() => client.start(dataDir: '.'));
    client.setSystemPermissions(
      const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
    );
    final settings = SettingsController(client);
    SettingsController.instance = settings;
    await tester.runAsync(settings.load);
    final host = (caps == null ? FakeWindowHost() : FakeWindowHost(caps: caps))
      ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    final workspace = Workspace(host: host);
    Workspace.instance = workspace;
    await tester.runAsync(workspace.init);
    HomeNavigation.reset();
    ConnectFlow.running.value = false;
    addTearDown(() => unawaited(client.dispose()));
    return HostEnv._(client, settings, host, workspace);
  }

  Future<void> useChineseAndDark(WidgetTester tester) async {
    await settings.update(
      (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
    );
    await tester.pump();
  }
}

/// Moves the shared clock by hand for the rest of the test, starting at
/// [start] (the start of a session, so that the duration begins at zero).
class ManualClock {
  ManualClock._(this._start) {
    SecondClock.source = () => _start.add(offset);
  }

  final DateTime _start;
  Duration offset = Duration.zero;

  /// Installs a clock that starts at [start] and puts the real one back when
  /// the test ends.
  static ManualClock install([DateTime? start]) {
    final clock = ManualClock._(start ?? DateTime.now());
    addTearDown(() => SecondClock.source = DateTime.now);
    return clock;
  }

  /// Moves time on by [by] and lets a tick of the shared clock reach the
  /// widgets.
  Future<void> advance(WidgetTester tester, Duration by) async {
    offset += by;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));
  }
}
