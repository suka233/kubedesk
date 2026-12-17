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

import '../../../windowing/fake_window_host.dart';

/// A group member with one screen at the given place.
KvmMember kvmMember(
  String id,
  String name,
  String platform, {
  List<(String, int, int, double, double)>? screens,
  bool online = true,
  bool direct = true,
  bool swap = false,
}) => KvmMember(
  deviceId: id,
  name: name,
  platform: platform,
  online: online,
  direct: direct,
  swapCtrlCommand: swap,
  screens: [
    for (final (display, w, h, x, y) in screens ?? [('1', 1920, 1080, 0.0, 0.0)])
      KvmScreen(deviceId: id, displayId: display, width: w, height: h, x: x, y: y),
  ],
);

/// This computer (a Mac, as the mock client is), a Windows computer with two screens to its
/// right, and a Linux computer to its left.
List<KvmMember> threeDevices(String localId) => [
  kvmMember(
    localId,
    'Studio Mac',
    'macos',
    screens: [('1', 2560, 1440, 0, 0)],
  ),
  kvmMember(
    'studio-pc',
    'Studio PC',
    'windows',
    screens: [('1', 1920, 1080, 2560, 0), ('2', 1920, 1080, 2560, 1080)],
  ),
  kvmMember(
    'studio-linux',
    'Studio Linux',
    'linux',
    screens: [('1', 1920, 1080, -1920, 180)],
  ),
];

KvmState kvmState({
  bool enabled = true,
  KvmRole role = KvmRole.idle,
  String? peerId,
  List<KvmMember> members = const [],
  bool captureSupported = true,
  KvmPermission permission = KvmPermission.granted,
  bool secureInputActive = false,
  String releaseHotkey = 'Ctrl+Alt+Shift+Esc',
  bool requireModifier = false,
  bool translatedKeys = false,
}) => KvmState(
  enabled: enabled,
  role: role,
  peerId: peerId,
  members: members,
  captureSupported: captureSupported,
  permission: permission,
  secureInputActive: secureInputActive,
  releaseHotkey: releaseHotkey,
  requireModifier: requireModifier,
  translatedKeys: translatedKeys,
);

/// A keyboard and mouse sharing interface that a test drives: it holds the state it is given,
/// writes down what it is asked and fails when told to.
class FakeKvm implements KvmApi {
  // ignore: prefer_initializing_formals
  FakeKvm(this._state, {List<KvmCandidate> candidates = const []}) : _candidates = candidates;

  KvmState _state;
  List<KvmCandidate> _candidates;
  final _states = StreamController<KvmState>.broadcast();
  final _candidateChanges = StreamController<List<KvmCandidate>>.broadcast();
  final _invites = StreamController<KvmInvite>.broadcast();

  /// Every call, as `name` or `name:argument`.
  final calls = <String>[];

  /// The arrangement last given to [setLayout].
  List<KvmScreen>? lastLayout;

  /// Errors to throw from the named call (`setEnabled`, `invite`, `switchTo`…) the next time.
  final failures = <String, KdError>{};

  @override
  KvmState get current => _state;
  @override
  Stream<KvmState> get state => Stream<KvmState>.multi((output) {
    final sub = _states.stream.listen(output.add, onDone: output.close);
    output.add(_state);
    output.onCancel = sub.cancel;
  }, isBroadcast: true);
  @override
  Stream<List<KvmCandidate>> get candidates => Stream<List<KvmCandidate>>.multi((output) {
    final sub = _candidateChanges.stream.listen(output.add, onDone: output.close);
    output.add(_candidates);
    output.onCancel = sub.cancel;
  }, isBroadcast: true);
  @override
  Stream<KvmInvite> get invites => _invites.stream;

  /// Replaces the state, as the core would report a change.
  void publish(KvmState Function(KvmState) change) {
    _state = change(_state);
    _states.add(_state);
  }

  /// The same state with other values.
  void update({
    bool? enabled,
    KvmRole? role,
    String? peerId,
    bool clearPeer = false,
    List<KvmMember>? members,
    bool? captureSupported,
    KvmPermission? permission,
    bool? secureInputActive,
    String? releaseHotkey,
    bool? requireModifier,
    bool? translatedKeys,
  }) => publish(
    (s) => kvmState(
      enabled: enabled ?? s.enabled,
      role: role ?? s.role,
      peerId: clearPeer ? null : (peerId ?? s.peerId),
      members: members ?? s.members,
      captureSupported: captureSupported ?? s.captureSupported,
      permission: permission ?? s.permission,
      secureInputActive: secureInputActive ?? s.secureInputActive,
      releaseHotkey: releaseHotkey ?? s.releaseHotkey,
      requireModifier: requireModifier ?? s.requireModifier,
      translatedKeys: translatedKeys ?? s.translatedKeys,
    ),
  );

  void setCandidates(List<KvmCandidate> list) {
    _candidates = list;
    _candidateChanges.add(list);
  }

  Future<void> _call(String name, [String? argument]) async {
    calls.add(argument == null ? name : '$name:$argument');
    final failure = failures.remove(name);
    if (failure != null) throw failure;
  }

  @override
  Future<void> setEnabled(bool on) async {
    await _call('setEnabled', '$on');
    update(enabled: on, role: on ? null : KvmRole.idle, clearPeer: !on);
  }

  @override
  Future<void> invite(String deviceId) => _call('invite', deviceId);

  @override
  Future<void> leaveGroup() async {
    await _call('leaveGroup');
    update(members: [_state.members.first]);
  }

  @override
  Future<void> removeMember(String deviceId) async {
    await _call('removeMember', deviceId);
    update(
      members: [
        for (final m in _state.members)
          if (m.deviceId != deviceId) m,
      ],
    );
  }

  @override
  Future<void> setLayout(List<KvmScreen> screens) async {
    lastLayout = screens;
    await _call('setLayout');
    update(
      members: [
        for (final m in _state.members)
          kvmMemberWith(m, [
            for (final s in screens)
              if (s.deviceId == m.deviceId) s,
          ]),
      ],
    );
  }

  @override
  Future<void> setSwapCtrlCommand(String deviceId, bool on) async {
    await _call('setSwapCtrlCommand', '$deviceId:$on');
    update(
      members: [
        for (final m in _state.members)
          if (m.deviceId == deviceId) kvmMemberWith(m, m.screens, swap: on) else m,
      ],
    );
  }

  @override
  Future<void> setReleaseHotkey(String hotkey) async {
    await _call('setReleaseHotkey', hotkey);
    update(releaseHotkey: hotkey);
  }

  @override
  Future<void> setRequireModifier(bool on) async {
    await _call('setRequireModifier', '$on');
    update(requireModifier: on);
  }

  @override
  Future<void> setTranslatedKeys(bool on) async {
    await _call('setTranslatedKeys', '$on');
    update(translatedKeys: on);
  }

  @override
  Future<void> switchTo(String? deviceId) async {
    await _call('switchTo', '$deviceId');
    if (deviceId == null) {
      update(role: KvmRole.idle, clearPeer: true);
    } else {
      update(role: KvmRole.sending, peerId: deviceId);
    }
  }
}

KvmMember kvmMemberWith(KvmMember m, List<KvmScreen> screens, {bool? swap}) => KvmMember(
  deviceId: m.deviceId,
  name: m.name,
  platform: m.platform,
  online: m.online,
  direct: m.direct,
  swapCtrlCommand: swap ?? m.swapCtrlCommand,
  screens: screens,
);

/// A mock client whose keyboard and mouse sharing is [fake].
class FakeKvmClient extends MockKubeDeskClient {
  FakeKvmClient({super.options});

  late FakeKvm fake;

  @override
  KvmApi get kvm => fake;
}

/// Client, settings and workspace of a test of keyboard and mouse sharing, installed as the
/// process-wide instances.
class KvmEnv {
  KvmEnv._(this.client, this.fake, this.settings, this.host, this.workspace);

  final FakeKvmClient client;
  final FakeKvm fake;
  final SettingsController settings;
  final FakeWindowHost host;
  final Workspace workspace;

  /// The ID of the member that is this computer.
  String get localId => fake.current.members.first.deviceId;

  static Future<KvmEnv> create(
    WidgetTester tester, {
    KvmState Function(String localId)? state,
    List<KvmCandidate> candidates = const [],
    MockOptions options = const MockOptions.test(
      initialSettings: AppSettings(serverAddress: 'https://example.com'),
    ),
  }) async {
    final client = FakeKvmClient(options: options);
    KubeDeskClient.instance = client;
    await tester.runAsync(() => client.start(dataDir: '.'));
    final localId = client.localDevice.id ?? 'local-desktop';
    client.fake = FakeKvm(
      state?.call(localId) ?? kvmState(members: threeDevices(localId)),
      candidates: candidates,
    );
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
    return KvmEnv._(client, client.fake, settings, host, workspace);
  }
}

/// Pumps [child] in the real app theme and localisation, in a window of [size].
Future<void> pumpKvm(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1100, 900),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    KdApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
  await tester.pump();
  await tester.pump();
}

/// Lets what a stream reported reach the screen.
Future<void> flushKvm(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Client, settings and workspace of a test that uses the sharing the mock client brings.
class MockKvmEnv {
  MockKvmEnv._(this.client, this.host, this.workspace);

  final MockKubeDeskClient client;
  final FakeWindowHost host;
  final Workspace workspace;

  static Future<MockKvmEnv> create(WidgetTester tester) async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        initialSettings: AppSettings(serverAddress: 'https://example.com'),
      ),
    );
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
    return MockKvmEnv._(client, host, workspace);
  }
}
