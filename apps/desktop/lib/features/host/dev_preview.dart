// Development entry that opens the application window and plays one scripted
// scene of the host-side features (sessions that control this computer, agent
// access, guest links), to look at them inside the real window shell. It is not
// used by the application. Run with
//   flutter run -d macos -t lib/features/host/dev_preview.dart
// and choose the scene with environment variables:
//   KD_PREVIEW_SCENE=host-sessions|host-sessions-expanded|host-panel|
//                    host-panel-expanded|host-panel-many|host-panel-permission|
//                    host-panel-detail|host-panel-chat|host-panel-message|
//                    host-panel-nameless|host-panel-workspace|
//                    host-panel-workspace-expanded|host-panel-workspace-virtual|
//                    host-panel-workspace-virtual-expanded|host-card-chat|host-service|
//                    settings-diagnostics|quit-hosted|agent-confirm|
//                    agent-confirm-queue|settings-assist|settings-agent-risk|
//                    share|share-result|share-signin|host-end-policy|host-end-idle|
//                    host-end-shutdown|host-end-network|host-end-here|
//                    host-reject-ip|host-reject-auth|
//                    elevation-request|host-panel-admin|host-panel-admin-expanded|
//                    host-sessions-admin|
//                    voice-incoming|voice-incoming-mic|voice-incoming-denied|
//                    host-panel-voice-calling|host-panel-voice-active|
//                    host-panel-voice-active-expanded|host-panel-voice-ended|
//                    host-panel-voice-mic|host-panel-voice-denied|host-sessions-voice|
//                    switch-request|switch-connecting|switch-failed|
//                    camera-request|camera-request-starting|camera-request-failed|
//                    host-panel-camera|host-panel-camera-expanded|host-sessions-camera|
//                    settings-camera|
//                    host-panel-annotating|host-panel-annotating-expanded|
//                    host-sessions-annotating
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_STEP_MS=<ms>       (mock step delay, default 600)
// `host-sessions-expanded`, `host-card-chat`, `share-result` and `share-signin`
// post real mouse events through the native window layer and need KUBEDESK_E2E=1.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../shell/settings_controller.dart';
import '../../windowing/multi_view_app.dart';
import '../../windowing/window_host.dart';
import '../../windowing/workspace.dart';
import '../home/home_navigation.dart';
import '../home/home_page.dart';
import '../settings/settings_assist.dart';
import 'host_banner.dart';
import 'host_control_pill.dart';
import 'host_coordinator.dart';
import 'host_panel_controller.dart';
import 'host_voice.dart';
import 'share_dialog.dart';

/// The mock client, with the camera of the hosted sessions set by hand, as the
/// mock opens a camera at once and cannot show it being opened, or refused.
class _HostPreviewClient extends MockKubeDeskClient {
  _HostPreviewClient({super.options});

  final _cameras = <String, _HostPreviewCamera>{};
  final cameraRequests = StreamController<IncomingCameraRequest>.broadcast();

  _HostPreviewCamera hostedCamera(String sessionId) =>
      _cameras.putIfAbsent(sessionId, () => _HostPreviewCamera(this, sessionId));

  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      hosted ? hostedCamera(sessionId) : super.sessionCamera(sessionId);

  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => cameraRequests.stream;
}

class _HostPreviewCamera implements CameraSession {
  _HostPreviewCamera(this._client, this._session);

  final _HostPreviewClient _client;
  final String _session;
  CameraViewState? _state = const CameraViewState();
  final _changes = StreamController<CameraViewState?>.broadcast();

  /// Why opening fails after the person here allowed it; null opens it.
  CameraFailure? failWith;

  @override
  CameraViewState? get state => _state;
  @override
  Stream<CameraViewState?> get changes => _changes.stream;

  void _show(CameraViewState state) {
    _state = state;
    _changes.add(state);
  }

  /// A question is out for [device].
  void ask(int device, {int id = 1}) {
    _show(CameraViewState(id: id, deviceId: device, phase: CameraPhase.awaitingConsent));
    _client.cameraRequests.add(
      IncomingCameraRequest(sessionId: _session, requestId: id, deviceId: device),
    );
  }

  void showViewing(int device) => _show(
    CameraViewState(
      id: 1,
      deviceId: device,
      phase: CameraPhase.viewing,
      textureId: 1,
      width: 1280,
      height: 720,
    ),
  );

  @override
  Future<CameraViewState?> refresh() async => _state;
  @override
  Future<List<CameraDevice>> listCameras() async => const [];
  @override
  Future<void> open(int deviceId) async {}
  @override
  Future<void> switchCamera(int deviceId) async {}

  @override
  Future<void> close() async =>
      _show(CameraViewState(id: _state?.id ?? 1, deviceId: _state?.deviceId ?? 1));

  @override
  Future<void> answer(int requestId, {required bool allow}) async {
    final device = _state?.deviceId ?? 1;
    if (!allow) {
      _show(CameraViewState(id: requestId, deviceId: device, failure: CameraFailure.denied));
      return;
    }
    _show(CameraViewState(id: requestId, deviceId: device, phase: CameraPhase.starting));
    final failure = failWith;
    if (failure != null) {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      _show(CameraViewState(id: requestId, deviceId: device, failure: failure));
    }
  }
}

String get _scene => Platform.environment['KD_PREVIEW_SCENE'] ?? 'host-sessions';

/// The scenes about a Windows computer that runs without being installed and
/// can switch to administrator mode.
bool get _elevationScene => _scene.startsWith('elevation') || _scene.contains('-admin');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final step = int.tryParse(env['KD_PREVIEW_STEP_MS'] ?? '') ?? 600;
  final client = _HostPreviewClient(
    options: MockOptions(
      stepDelay: Duration(milliseconds: step),
      platform: _elevationScene ? DevicePlatform.windows : DevicePlatform.macos,
      windowsPortableElevation: _elevationScene,
      elevationOutcome: _elevationScene
          ? MockElevationOutcome.granted
          : MockElevationOutcome.unavailable,
      initialSettings: AppSettings(
        serverAddress: 'https://example.com',
        theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();

  Workspace.instance = Workspace();
  await Workspace.instance.init();
  HostCoordinator(client: client, workspace: Workspace.instance).start();

  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      bannerBuilder: (context) => const HostBanner(),
      controlNoteBuilder: (context, place) => HostControlPill(place: place),
      homeBuilder: (context) => _Scene(client: client),
    ),
  );
}

class _Scene extends StatefulWidget {
  const _Scene({required this.client});

  final _HostPreviewClient client;

  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_play()));
  }

  Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _play() async {
    await _wait(1500);
    if (!mounted) return;
    final client = widget.client;
    switch (_scene) {
      case 'host-sessions':
        _sessions(client);
      case 'host-end-policy' ||
          'host-end-idle' ||
          'host-end-shutdown' ||
          'host-end-network' ||
          'host-end-here':
        // A controller is connected for a moment, then the session ends.
        if (_scene == 'host-end-idle') {
          client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
        }
        final info = client.simulateHostSession(controllerName: 'Alice Chen');
        await _wait(1800);
        client.simulateHostSessionEnd(
          info.sessionId,
          switch (_scene) {
            'host-end-shutdown' => HostSessionEndReason.hostShutdown,
            'host-end-network' => HostSessionEndReason.network,
            'host-end-here' => HostSessionEndReason.disconnectedByHost,
            'host-end-idle' => HostSessionEndReason.idleTimeout,
            _ => HostSessionEndReason.endedByPolicy,
          },
        );
      case 'host-reject-ip':
        client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: '203.0.113.5');
      case 'host-reject-auth':
        // Five failed authentications in a row from one address merge into one notice.
        for (var i = 0; i < 5; i++) {
          client.simulateHostRejection(
            HostRejectionCode.authenticationFailed,
            sourceAddress: '203.0.113.5',
          );
        }
      case 'host-sessions-expanded':
        _sessions(client);
        await _wait(600);
        await _clickTooltip('Show permissions');
        await _wait(300);
        // Narrow one item so that the summary and a switched-off row show.
        await _clickText('Write clipboard');
      case 'host-panel':
        client.simulateHostSession(controllerName: 'Alex Chen');
      case 'host-panel-expanded':
        client.simulateHostSession(controllerName: 'Alex Chen');
        await _wait(900);
        HostPanelController.current?.toggleCollapsed();
      case 'host-panel-permission':
        client.setSystemPermissions(
          const SystemPermissionStatus(
            applicable: true,
            screenRecording: true,
            accessibility: false,
          ),
        );
        client.simulateHostSession(controllerName: 'Alex Chen');
        await _wait(900);
        HostPanelController.current?.toggleCollapsed();
      case 'host-panel-detail':
        // Let in automatically, through a relay, from a Mac; the controller is
        // typing right now.
        final info = client.simulateHostSession(
          controllerName: 'Unattended Desk',
          controllerPlatform: DevicePlatform.macos,
          path: LinkPath.relayQuic,
          approval: SessionApproval.automatic,
        );
        await _wait(900);
        HostPanelController.current?.toggleCollapsed();
        await _wait(500);
        client.simulateHostActivity(info.sessionId, HostActivityKind.input);
      case 'host-panel-chat':
        final info = client.simulateHostSession(controllerName: 'Alex Chen');
        await _wait(600);
        client.simulateHostChatMessage(info.sessionId, 'Hi! Can you see my screen?');
        await client.hostGroupChat!.send('Yes, I can. Go ahead.');
        client.simulateHostChatMessage(
          info.sessionId,
          'Great, I will fix the printer settings now.',
        );
        await _wait(400);
        HostPanelController.current?.openChat(info.sessionId);
      case 'host-panel-message':
        final info = client.simulateHostSession(controllerName: 'Alex Chen');
        await _wait(900);
        client.simulateHostChatMessage(info.sessionId, 'Can you open the print dialog for me?');
      case 'host-panel-workspace' ||
          'host-panel-workspace-expanded' ||
          'host-panel-workspace-virtual' ||
          'host-panel-workspace-virtual-expanded':
        // A phone controller has one window of this computer resized, or moved to
        // a virtual display.
        final info = client.simulateHostSession(
          controllerName: 'Alex Chen',
          controllerPlatform: DevicePlatform.android,
        );
        await _wait(900);
        client.simulateWorkspaceAdjustment(
          info.sessionId,
          HostWorkspaceAdjustment(
            windowId: 10,
            title: 'Project notes',
            appName: 'Notes',
            virtualDisplay: _scene.contains('virtual'),
          ),
        );
        if (_scene.endsWith('-expanded')) {
          await _wait(500);
          HostPanelController.current?.toggleCollapsed();
        }
      case 'elevation-request':
        // A controller asks for administrator access; the countdown is long
        // enough to look at the window.
        client.simulateElevationRequest(
          peerName: 'Alex Chen',
          peerId: '482907133',
          fingerprint: '9F3A 21C8 7B4E D056 1A9C 3E72 B804 5D1F',
          timeout: const Duration(seconds: 58),
        );
      case 'host-panel-admin' || 'host-panel-admin-expanded' || 'host-sessions-admin':
        // Somebody controls this computer, and the person here allowed
        // administrator access a moment ago.
        client.simulateHostSession(
          controllerName: 'Alex Chen',
          controllerPlatform: DevicePlatform.windows,
        );
        await _wait(600);
        final request = client.simulateElevationRequest(
          peerName: 'Alex Chen',
          peerId: '482907133',
          fingerprint: '9F3A 21C8 7B4E D056 1A9C 3E72 B804 5D1F',
        );
        await client.answerElevation(request.id, allow: true);
        if (_scene == 'host-panel-admin-expanded') {
          await _wait(900);
          HostPanelController.current?.toggleCollapsed();
        }
      case 'voice-incoming' || 'voice-incoming-mic' || 'voice-incoming-denied':
        // The controller calls; the window rings. With a microphone that the
        // system has not been asked about yet, or that it refuses, pressing
        // Answer shows the question in the window.
        final info = _callSession(client);
        if (_scene == 'voice-incoming-mic') {
          client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
        } else if (_scene == 'voice-incoming-denied') {
          client.simulateMicrophonePermission(MicrophonePermission.denied);
        }
        client.simulateIncomingVoiceCall(info.sessionId, hosted: true);
        if (_scene != 'voice-incoming') {
          await _wait(900);
          final live = HostVoice.of(client)!.liveOf(info.sessionId);
          await live.pickUp();
        }
      case 'host-panel-voice-calling' ||
          'host-panel-voice-active' ||
          'host-panel-voice-active-expanded' ||
          'host-panel-voice-ended' ||
          'host-panel-voice-mic' ||
          'host-panel-voice-denied' ||
          'host-sessions-voice':
        final info = _callSession(client);
        await _wait(900);
        final live = HostVoice.of(client)!.liveOf(info.sessionId);
        if (_scene == 'host-panel-voice-mic') {
          client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
        } else if (_scene == 'host-panel-voice-denied') {
          client.simulateMicrophonePermission(MicrophonePermission.denied);
        }
        await live.start();
        if (_scene == 'host-panel-voice-active' ||
            _scene == 'host-panel-voice-active-expanded' ||
            _scene == 'host-sessions-voice') {
          await _wait(400);
          client.simulateVoicePeerAnswer(info.sessionId, hosted: true);
          await live.toggleMute();
        }
        if (_scene == 'host-panel-voice-ended') {
          await _wait(400);
          client.simulateVoicePeerHangUp(info.sessionId, hosted: true);
        }
        if (_scene == 'host-panel-voice-active-expanded') {
          await _wait(600);
          HostPanelController.current?.toggleCollapsed();
        }
      case 'switch-request' || 'switch-connecting' || 'switch-failed':
        // The controller asks to be controlled in turn. After agreeing, the
        // connection takes long enough to look at (or fails).
        final info = client.simulateHostSession(
          controllerName: 'Alex Chen',
          controllerId: '482907133',
          controllerPlatform: DevicePlatform.windows,
        );
        await _wait(900);
        final id = client.simulateControlSwitchRequest(info.sessionId);
        if (_scene != 'switch-request') {
          await _wait(900);
          if (_scene == 'switch-failed') {
            client.nextControlSwitchFailure = ControlSwitchReason.connectionFailed;
          }
          unawaited(client.answerControlSwitch(info.sessionId, id, allow: true));
        }
      case 'camera-request' || 'camera-request-starting' || 'camera-request-failed':
        // The controller asks to look at the camera. After allowing, the camera
        // takes long enough to look at (or the system refuses it).
        final info = _cameraSession(client);
        await _wait(900);
        final camera = client.hostedCamera(info.sessionId);
        camera.ask(1);
        if (_scene != 'camera-request') {
          await _wait(900);
          if (_scene == 'camera-request-failed') camera.failWith = CameraFailure.permissionDenied;
          unawaited(camera.answer(1, allow: true));
        }
      case 'host-panel-camera' || 'host-panel-camera-expanded' || 'host-sessions-camera':
        // The camera is on for the controller: the notice stays until it is off.
        final info = _cameraSession(client);
        await _wait(900);
        client.hostedCamera(info.sessionId).showViewing(1);
        if (_scene == 'host-panel-camera-expanded') {
          await _wait(900);
          HostPanelController.current?.toggleCollapsed();
        }
      case 'host-panel-annotating' ||
          'host-panel-annotating-expanded' ||
          'host-sessions-annotating':
        // The controller draws on this screen: the notes stay until the board
        // is cleared or annotation is closed.
        final info = client.simulateHostSession(
          controllerName: 'Alex Chen',
          controllerId: '482907133',
          controllerPlatform: DevicePlatform.windows,
        );
        await _wait(900);
        client.simulateHostAnnotating(info.sessionId);
        if (_scene == 'host-panel-annotating-expanded') {
          await _wait(900);
          HostPanelController.current?.toggleCollapsed();
        }
      case 'settings-camera':
        await _openSettings('settings-unattended-camera');
      case 'host-panel-nameless':
        client.simulateHostSession(controllerName: '', controllerId: '482907133');
        await _wait(900);
        HostPanelController.current?.toggleCollapsed();
      case 'host-card-chat':
        final info = client.simulateHostSession(
          controllerName: 'Alex Chen',
          controllerPlatform: DevicePlatform.macos,
        );
        await _wait(500);
        client.simulateHostChatMessage(info.sessionId, 'Hi! Can you see my screen?');
        await client.hostGroupChat!.send('Yes, I can. Go ahead.');
        await _wait(300);
        await _clickKey(ValueKey('host-card-chat-${info.sessionId}'));
      case 'host-service':
        client.setHostBackend(HostBackend.service);
      case 'settings-diagnostics':
        client.setHostBackend(HostBackend.service);
        await _openSettings('settings-app-identity');
      case 'quit-hosted':
        _sessions(client);
        await _wait(600);
        unawaited(Workspace.instance.requestCloseWindow(Workspace.instance.mainWindow.viewId));
      case 'host-panel-many':
        _sessions(client);
        await _wait(900);
        HostPanelController.current?.toggleCollapsed();
      case 'agent-confirm':
        await client.setAgentEnabled(true);
        client.simulateAgentConfirmation(
          peerName: 'Build agent',
          method: 'exec',
          summary: 'git -C ~/projects/site pull --rebase && npm ci && npm run build',
        );
      case 'agent-confirm-queue':
        await client.setAgentEnabled(true);
        client
          ..simulateAgentConfirmation(
            peerName: 'Build agent',
            method: 'files.upload',
            summary: '~/Documents/report-2026.pdf  ->  /srv/uploads/report-2026.pdf',
          )
          ..simulateAgentConfirmation(
            peerName: 'Build bot',
            method: 'terminal.open',
            summary: '/bin/zsh',
          );
      case 'settings-assist':
        await _assistState(client);
        await _openSettings('settings-agent-access');
      case 'settings-agent-risk':
        await _openSettings('settings-agent-access');
        await _wait(300);
        if (mounted) unawaited(showAgentRiskDialog(context));
      case 'share':
        await showGuestShareDialog(context);
      case 'share-result':
        unawaited(showGuestShareDialog(context));
        await _wait(700);
        await _clickButton<FilledButton>('Create link');
      case 'share-signin':
        client.signedInAccount = null;
        unawaited(showGuestShareDialog(context));
        await _wait(700);
        await _clickButton<FilledButton>('Create link');
    }
  }

  /// Somebody controls this computer and may ask for the camera.
  HostSessionInfo _cameraSession(MockKubeDeskClient client) => client.simulateHostSession(
    controllerName: 'Alex Chen',
    controllerId: '482907133',
    controllerPlatform: DevicePlatform.windows,
  );

  /// Somebody controls this computer and may use voice.
  HostSessionInfo _callSession(MockKubeDeskClient client) => client.simulateHostSession(
    controllerName: 'Alex Chen',
    controllerId: '482907133',
    controllerPlatform: DevicePlatform.windows,
    permissions: const {Permission.view, Permission.input, Permission.clipboard, Permission.voice},
  );

  void _sessions(MockKubeDeskClient client) {
    client
      ..simulateHostSession(controllerName: 'Admin Console')
      ..simulateHostSession(
        controllerName: 'Alice Chen',
        permissions: const {Permission.view, Permission.input, Permission.clipboard},
      );
  }

  /// Agent access on, a few audited calls and the paused notice.
  Future<void> _assistState(MockKubeDeskClient client) async {
    await client.setAgentEnabled(true);
    await client.setLanDiscovery(true);
    for (final (method, allowed) in const [
      ('screenshot', true),
      ('mouse.click', true),
      ('exec', false),
      ('files.upload', true),
      ('terminal.open', false),
    ]) {
      client.simulateAgentActivity(peerName: 'Build agent', method: method, allowed: allowed);
    }
    client.simulateAgentPaused(true);
  }

  Future<void> _openSettings(String keyName) async {
    HomeNavigation.openSettings();
    await _wait(900);
    final target = _elementWithKey(ValueKey(keyName));
    if (target != null && target.mounted) {
      await Scrollable.ensureVisible(target, alignment: 0.15);
    }
  }

  BuildContext? _elementWithKey(Key key) {
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      if (e.widget.key == key) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  Future<Offset?> _centerOf(bool Function(Widget w) match) async {
    RenderBox? box;
    void visit(Element e) {
      if (box != null) return;
      if (match(e.widget)) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize) box = ro;
        if (box != null) return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final b = box;
    if (b == null) return null;
    return b.localToGlobal(b.size.center(Offset.zero));
  }

  Future<void> _click(Offset local) async {
    final host = Workspace.instance.host;
    if (host is! NativeWindowHost) return;
    final viewId = Workspace.instance.mainWindow.viewId;
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(local);
    await host.debugMouse('down', viewId, at);
    await _wait(80);
    await host.debugMouse('up', viewId, at);
  }

  Future<void> _clickKey(Key key) async {
    final c = await _centerOf((w) => w.key == key);
    if (c != null) await _click(c);
  }

  Future<void> _clickTooltip(String message) async {
    final c = await _centerOf((w) => w is Tooltip && w.message == message);
    if (c != null) await _click(c);
  }

  Future<void> _clickText(String text) async {
    final c = await _centerOf((w) => w is Text && w.data == text);
    if (c != null) await _click(c);
  }

  /// Presses the button of type [B] whose label is [label].
  Future<void> _clickButton<B extends Widget>(String label) async {
    Offset? at;
    void visit(Element e) {
      if (at != null) return;
      if (e.widget is B) {
        var hasLabel = false;
        void look(Element c) {
          final w = c.widget;
          if (w is Text && w.data == label) hasLabel = true;
          if (!hasLabel) c.visitChildren(look);
        }

        e.visitChildren(look);
        final ro = e.renderObject;
        if (hasLabel && ro is RenderBox && ro.hasSize) {
          at = ro.localToGlobal(ro.size.center(Offset.zero));
          return;
        }
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final target = at;
    if (target != null) await _click(target);
  }

  @override
  Widget build(BuildContext context) => const HomePage();
}
