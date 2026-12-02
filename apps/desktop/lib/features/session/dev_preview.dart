// Development entry that opens the application window with one mock session
// already connected, to look at the session page inside the real window shell.
// It is not used by the application. Run with
//   flutter run -d macos -t lib/features/session/dev_preview.dart
// and tune it with environment variables:
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_MODE=fit|original|stretch   KD_PREVIEW_PEER=<mock peer id>
//   KD_PREVIEW_CURSOR=off  (start with the remote cursor hidden)
//   KD_PREVIEW_SWAP=1      (start with the mouse buttons swapped)
//   KD_PREVIEW_FILES=1  KD_PREVIEW_CHAT=1  KD_PREVIEW_PIN=1  KD_PREVIEW_STATS=1
//   KD_PREVIEW_END=<seconds until the session ends>
//   KD_PREVIEW_END_REASON=remote|network|timeout|offline|permission_denied|...
//       (why it ends, default remote)
//   KD_PREVIEW_SCRIPT=1  (with KUBEDESK_E2E=1) post real mouse events through
//       the native window layer and print `PREVIEW ...` lines with the result
//   KD_PREVIEW_CLICK=display|scale|quality|more|info|audio|voice|privacy
//       (with the script) click that toolbar button and hold, so a menu can be
//       photographed; `picture` clicks the middle of the picture and `hover`
//       only moves the pointer into it
//   KD_PREVIEW_STATE=restart,privacy,recording,policy,revoked,hostviewonly,viewonly,
//                    stalled,reconnecting,secure-desktop,accessibility,elevated,
//                    injection,second-display,chat
//       drive the mock session into these states (comma separated)
//   KD_PREVIEW_DIALOG=record|power-restart|power-lock|power-logout|folder
//       open that dialog by itself after the first seconds
//   KD_PREVIEW_ELEVATE=available|waiting|working|reconnecting|admin|rejected|failed
//       a Windows computer that can switch to administrator mode, and how the
//       request stands (`failed` with KD_PREVIEW_ELEVATE_REASON, for example
//       uac_cancelled); with `available`, KD_PREVIEW_CLICK=more shows the entry
//   KD_PREVIEW_FOLLOW=1  cursor follow: the other side's cursor moves by itself
//       every two seconds and is drawn where it really is
//   KD_PREVIEW_VOICE=available|calling|ringing|active|active-muted|peer-muted|
//                    declined|no-answer|hung-up|busy|peer-mic|revoked|mic-explain|
//                    mic-denied|mic-ended
//       the voice call of the session, as it stands a moment after the window
//       appeared (`available`: only the button; `mic-explain` and `mic-denied`
//       press the button with a microphone the system has not been asked about,
//       or refuses)
//   KD_PREVIEW_SWITCH=available|waiting|connecting|declined|timeout|failed|done|
//                     peer-unsupported|host-unavailable|platform|busy
//       swapping who controls whom: how the request stands (a notice), or why
//       the entry cannot be used (with KD_PREVIEW_CLICK=more)
//   KD_PREVIEW_CAMERA=available|picker|waiting|starting|viewing|no-picture|denied|
//                     permission|busy|revoked|notfound|policy|closed
//       the other computer's camera: `available` only has the entry (with
//       KD_PREVIEW_CLICK=more), `picker` opens the list of cameras, the rest open
//       the camera tab in that state (the picture is a painted stand-in)
//   KD_PREVIEW_WINSESSION=choosing|choosing-login|rdp|console|disconnected|
//                         preparing|ended
//       a Windows computer with several sessions: the list for the first choice,
//       the session that is on (with KD_PREVIEW_CLICK=winbadge the list to
//       switch), its picture paused or being made ready, or how it ended
//   KD_PREVIEW_SIZE=<width>x<height>  (with KUBEDESK_E2E=1) resize the window, for
//       example 480x720 to look at a narrow one
//   KD_PREVIEW_ANNOTATE=on|draw|fade|cleared|closed|revoked
//       annotation: `on` is the bar with an empty board, `draw` has marks of every
//       tool on it, `fade` is the same with fading on; `cleared`, `closed` and
//       `revoked` draw, then the other side ends annotation a few seconds later
//       (look for the note)
//   KD_PREVIEW_CLICK2=<text>  (with KD_PREVIEW_CLICK) after the first click, click
//       the text with that label too, for example `Swap control direction`
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../windowing/multi_view_app.dart';
import '../../windowing/window_host.dart';
import '../../windowing/workspace.dart';
import '../annotation/annotation_live.dart';
import '../camera/camera_live.dart';
import '../camera/camera_page.dart';
import '../camera/camera_picker.dart';
import 'remote_video_view.dart';
import 'session_assist.dart';
import 'session_assist_dialogs.dart';
import 'session_page.dart';
import 'session_view_state.dart';
import 'video_geometry.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final follow = env['KD_PREVIEW_FOLLOW'] == '1';
  final client = _PreviewClient(
    options: MockOptions(cursorFollow: follow, remoteCursorMoves: follow),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  await SettingsController.instance.update(
    (s) => s.copyWith(
      theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
      language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
    ),
  );

  final elevate = env['KD_PREVIEW_ELEVATE'];
  final windowsPreset = env['KD_PREVIEW_WINSESSION'];
  final RemoteSession session = windowsPreset != null
      ? _WindowsPreviewSession(_windowsStateFor(windowsPreset))
      : elevate != null
      ? _ElevationPreviewSession()
      : await client.connect(ConnectRequest(peerId: env['KD_PREVIEW_PEER'] ?? 'office-pc'));
  SessionViewState.of(session)
    ..scaleMode = switch (env['KD_PREVIEW_MODE']) {
      'original' => VideoScaleMode.original,
      'stretch' => VideoScaleMode.stretch,
      _ => VideoScaleMode.fit,
    }
    ..showRemoteCursor = env['KD_PREVIEW_CURSOR'] != 'off'
    ..swapMouseButtons = env['KD_PREVIEW_SWAP'] == '1'
    ..filesOpen = env['KD_PREVIEW_FILES'] == '1'
    ..chatOpen = env['KD_PREVIEW_CHAT'] == '1'
    ..toolbarPinned = env['KD_PREVIEW_PIN'] == '1'
    ..statsOverlay = env['KD_PREVIEW_STATS'] == '1';

  final end = int.tryParse(env['KD_PREVIEW_END'] ?? '');
  if (end != null && session is MockRemoteSession) {
    final reason = env['KD_PREVIEW_END_REASON'] ?? 'remote';
    Timer(Duration(seconds: end), () => session.mockEndSession(reason));
  }
  if (env['KD_PREVIEW_CHAT'] == '1' && session is MockRemoteSession) {
    session.simulateRemoteChat('Hello from the other side');
  }

  Workspace.instance = Workspace();
  await Workspace.instance.init();
  Workspace.instance.openSession(session);

  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      homeBuilder: (_) => const SizedBox.shrink(),
      cameraBuilder: (context, s) =>
          CameraPage(session: s, pictureBuilder: (context, state) => const _FakeCameraFeed()),
    ),
  );

  if (elevate != null) unawaited(_driveElevation(session, elevate));
  if (windowsPreset != null && session is _WindowsPreviewSession) {
    unawaited(_driveWindows(session, windowsPreset));
  }
  unawaited(_resizeWindow());
  unawaited(_driveCamera(session));
  unawaited(_driveVoice(client));
  unawaited(_driveSwitch(client, session));
  unawaited(_driveAssistance(session));
  unawaited(_driveAnnotation(session));
  if (env['KD_PREVIEW_SCRIPT'] == '1') {
    unawaited(_script(session, view: SessionViewState.of(session)));
  }
}

/// The mock client, with the voice call and the swap of the one session of the
/// preview set by hand, as the mock cannot be in every state of them.
class _PreviewClient extends MockKubeDeskClient {
  _PreviewClient({super.options});

  final voice = _PreviewVoice();
  final previewCamera = _PreviewCamera();
  final switchEvents = StreamController<ControlSwitchEvent>.broadcast();
  ControlSwitchReason? switchUnavailable;

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) =>
      hosted ? super.sessionVoice(sessionId, hosted: true) : voice;

  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      hosted ? super.sessionCamera(sessionId, hosted: true) : previewCamera;

  @override
  Stream<ControlSwitchEvent> get controlSwitchEvents => switchEvents.stream;

  @override
  Future<ControlSwitchAvailability> controlSwitchAvailability(String sessionId) async =>
      ControlSwitchAvailability(switchUnavailable);

  @override
  Future<void> requestControlSwitch(String sessionId) async {}
}

/// A call whose state the preview gives.
class _PreviewVoice implements VoiceSession {
  VoiceCallState? _state = const VoiceCallState();
  final _changes = StreamController<VoiceCallState?>.broadcast();
  MicrophonePermission permission = MicrophonePermission.granted;
  int _id = 0;

  @override
  VoiceCallState? get state => _state;
  @override
  Stream<VoiceCallState?> get changes => _changes.stream;

  void show(VoiceCallState state) {
    _state = state;
    _changes.add(state);
  }

  @override
  Future<VoiceCallState?> refresh() async => _state;
  @override
  Future<MicrophonePermission> microphonePermission() async => permission;
  @override
  Future<MicrophonePermission> requestMicrophonePermission() async => permission;
  @override
  Future<int> call() async {
    show(VoiceCallState(id: ++_id, phase: VoicePhase.outgoing));
    return _id;
  }

  @override
  Future<void> answer(int callId) async =>
      show(VoiceCallState(id: callId, phase: VoicePhase.active));
  @override
  Future<void> reject(int callId) async => show(VoiceCallState(id: callId));
  @override
  Future<void> hangUp(int callId) async => show(VoiceCallState(id: callId));
  @override
  Future<void> setMuted(int callId, bool muted) async => show(
    VoiceCallState(
      id: callId,
      phase: VoicePhase.active,
      localMuted: muted,
      peerMuted: _state?.peerMuted ?? false,
    ),
  );
}

/// Puts the call of a [_PreviewClient] into the state of KD_PREVIEW_VOICE, a few
/// seconds after the window appeared.
Future<void> _driveVoice(_PreviewClient client) async {
  final voice = client.voice;
  final preset = Platform.environment['KD_PREVIEW_VOICE'];
  if (preset == null) return;
  if (preset == 'mic-explain' || preset == 'mic-denied') {
    // The question comes when the button is pressed (KD_PREVIEW_CLICK=voice).
    voice.permission = preset == 'mic-explain'
        ? MicrophonePermission.notDetermined
        : MicrophonePermission.denied;
    return;
  }
  await Future<void>.delayed(const Duration(milliseconds: 2200));
  VoiceCallState ended(VoiceEndReason reason) => VoiceCallState(id: 1, endReason: reason);
  // A call that ended is told only if it was on: let it be placed first.
  const endings = {'declined', 'no-answer', 'hung-up', 'busy', 'peer-mic', 'revoked', 'mic-ended'};
  if (endings.contains(preset)) {
    voice.show(const VoiceCallState(id: 1, phase: VoicePhase.outgoing));
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  switch (preset) {
    case 'calling':
      voice.show(const VoiceCallState(id: 1, phase: VoicePhase.outgoing));
    case 'ringing':
      voice.show(const VoiceCallState(id: 1, phase: VoicePhase.incoming));
    case 'active':
      voice.show(const VoiceCallState(id: 1, phase: VoicePhase.active));
    case 'active-muted':
      voice.show(const VoiceCallState(id: 1, phase: VoicePhase.active, localMuted: true));
    case 'peer-muted':
      voice.show(const VoiceCallState(id: 1, phase: VoicePhase.active, peerMuted: true));
    case 'declined':
      voice.show(ended(VoiceEndReason.peerRejected));
    case 'no-answer':
      voice.show(ended(VoiceEndReason.timeout));
    case 'hung-up':
      voice.show(ended(VoiceEndReason.peerHungUp));
    case 'busy':
      voice.show(ended(VoiceEndReason.busy));
    case 'peer-mic':
      voice.show(ended(VoiceEndReason.peerMicrophonePermissionDenied));
    case 'revoked':
      voice.show(ended(VoiceEndReason.revoked));
    case 'mic-ended':
      voice.show(ended(VoiceEndReason.microphonePermissionDenied));
  }
}

/// Gives the swap of a [_PreviewClient] the state of KD_PREVIEW_SWITCH, a few
/// seconds after the window appeared.
Future<void> _driveSwitch(_PreviewClient client, RemoteSession session) async {
  final preset = Platform.environment['KD_PREVIEW_SWITCH'];
  if (preset == null) return;
  switch (preset) {
    case 'peer-unsupported':
      client.switchUnavailable = ControlSwitchReason.peerUnsupported;
    case 'host-unavailable':
      client.switchUnavailable = ControlSwitchReason.hostUnavailable;
    case 'platform':
      client.switchUnavailable = ControlSwitchReason.unsupportedPlatform;
    case 'busy':
      client.switchUnavailable = ControlSwitchReason.busy;
  }
  await Future<void>.delayed(const Duration(milliseconds: 2200));
  void emit(ControlSwitchPhase phase, [ControlSwitchReason? reason]) => client.switchEvents.add(
    ControlSwitchEvent(
      sessionId: session.sessionId,
      requestId: 1,
      phase: phase,
      reason: reason,
    ),
  );
  switch (preset) {
    case 'waiting':
      emit(ControlSwitchPhase.requested);
    case 'connecting':
      emit(ControlSwitchPhase.connecting);
    case 'declined':
      emit(ControlSwitchPhase.failed, ControlSwitchReason.declined);
    case 'timeout':
      emit(ControlSwitchPhase.failed, ControlSwitchReason.timedOut);
    case 'failed':
      emit(ControlSwitchPhase.failed, ControlSwitchReason.connectionFailed);
    case 'done':
      emit(ControlSwitchPhase.completed);
  }
}

/// The other computer's camera on the one session of the preview, whose state the
/// preview gives.
class _PreviewCamera implements CameraSession {
  CameraViewState? _state = const CameraViewState();
  final _changes = StreamController<CameraViewState?>.broadcast();
  int _id = 0;

  static const devices = [
    CameraDevice(
      id: 1,
      name: 'FaceTime HD Camera',
      resolutions: [CameraResolution(640, 480), CameraResolution(1280, 720)],
    ),
    CameraDevice(
      id: 2,
      name: 'Logitech C920 HD Pro Webcam',
      resolutions: [CameraResolution(1920, 1080)],
    ),
  ];

  @override
  CameraViewState? get state => _state;
  @override
  Stream<CameraViewState?> get changes => _changes.stream;

  void show(CameraViewState state) {
    _state = state;
    _changes.add(state);
  }

  void phase(CameraPhase phase, {int device = 1, int? texture, CameraFailure? failure}) => show(
    CameraViewState(
      id: _id,
      deviceId: device,
      phase: phase,
      failure: failure,
      textureId: texture,
      width: texture == null ? null : 1280,
      height: texture == null ? null : 720,
    ),
  );

  @override
  Future<CameraViewState?> refresh() async => _state;
  @override
  Future<List<CameraDevice>> listCameras() async => devices;
  @override
  Future<void> open(int deviceId) async {
    _id++;
    phase(CameraPhase.awaitingConsent, device: deviceId);
  }

  @override
  Future<void> switchCamera(int deviceId) => open(deviceId);
  @override
  Future<void> close() async => show(CameraViewState(id: _id, deviceId: _state?.deviceId ?? 1));
  @override
  Future<void> answer(int requestId, {required bool allow}) async {}
}

/// A stand-in for the picture of a camera: a room with a window, a shelf and a
/// person at a desk, painted, so that the tab can be looked at without opening
/// a real camera.
class _FakeCameraFeed extends StatelessWidget {
  const _FakeCameraFeed();

  @override
  Widget build(BuildContext context) =>
      const CustomPaint(painter: _FeedPainter(), size: Size.infinite);
}

class _FeedPainter extends CustomPainter {
  const _FeedPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // The wall, lit from the window side.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFD9C7A8), Color(0xFF8E7F6A)],
        ).createShader(Offset.zero & size),
    );
    // A window.
    final window = Rect.fromLTWH(w * 0.08, h * 0.12, w * 0.24, h * 0.42);
    canvas.drawRect(window, Paint()..color = const Color(0xFFBFE3F5));
    final frame = Paint()
      ..color = const Color(0xFFF4F1EA)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.008;
    canvas
      ..drawRect(window, frame)
      ..drawLine(window.topCenter, window.bottomCenter, frame)
      ..drawLine(window.centerLeft, window.centerRight, frame);
    // A shelf with a few books.
    final shelf = Rect.fromLTWH(w * 0.66, h * 0.3, w * 0.28, h * 0.02);
    canvas.drawRect(shelf, Paint()..color = const Color(0xFF5B4632));
    const books = [Color(0xFF3B5BA5), Color(0xFFB5483C), Color(0xFF4C8B63), Color(0xFFD1A23B)];
    for (var i = 0; i < books.length; i++) {
      canvas.drawRect(
        Rect.fromLTWH(
          w * (0.68 + i * 0.05),
          h * (0.19 + i % 2 * 0.02),
          w * 0.04,
          h * (0.11 - i % 2 * 0.02),
        ),
        Paint()..color = books[i],
      );
    }
    // The desk.
    canvas.drawRect(
      Rect.fromLTWH(0, h * 0.78, w, h * 0.22),
      Paint()..color = const Color(0xFF5A4634),
    );
    // A person: shoulders and a head.
    final body = RRect.fromRectAndCorners(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.86), width: w * 0.36, height: h * 0.5),
      topLeft: Radius.circular(w * 0.14),
      topRight: Radius.circular(w * 0.14),
    );
    canvas.drawRRect(body, Paint()..color = const Color(0xFF2F4A6B));
    canvas.drawCircle(Offset(w * 0.5, h * 0.5), h * 0.13, Paint()..color = const Color(0xFFE2B895));
    canvas.drawArc(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.485), width: h * 0.27, height: h * 0.27),
      3.3,
      2.6,
      true,
      Paint()..color = const Color(0xFF3A2A20),
    );
    // A soft vignette, as a lens gives.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = RadialGradient(
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.35)],
          stops: const [0.6, 1],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_FeedPainter oldDelegate) => false;
}

/// Puts the camera of the preview into the state of KD_PREVIEW_CAMERA, a few
/// seconds after the window appeared.
Future<void> _driveCamera(RemoteSession session) async {
  final preset = Platform.environment['KD_PREVIEW_CAMERA'];
  if (preset == null || preset == 'available') return;
  await Future<void>.delayed(const Duration(milliseconds: 2200));
  final client = KubeDeskClient.instance;
  final camera = client is _PreviewClient ? client.previewCamera : null;
  final live = CameraLive.forSession(session);
  if (camera == null || live == null) return;
  if (preset == 'picker') {
    final context = _findPage();
    if (context != null && context.mounted) {
      final device = await showCameraPicker(context, live: live, peerName: session.peerName);
      debugPrint('PREVIEW picked ${device?.id}');
    }
    return;
  }
  await live.loadDevices();
  await live.open(_PreviewCamera.devices.first);
  final context = _findPage();
  final l = lookupAppLocalizations(
    Locale(SettingsController.instance.value.language == LanguageSetting.zh ? 'zh' : 'en'),
  );
  Workspace.instance.openCamera(
    session,
    title: l.cameraTabTitle(session.peerName),
    onClose: live.close,
  );
  if (context == null) return;
  await Future<void>.delayed(const Duration(milliseconds: 500));
  switch (preset) {
    case 'starting':
      camera.phase(CameraPhase.starting);
    case 'viewing':
      camera.phase(CameraPhase.viewing, texture: 1);
    case 'no-picture':
      camera.phase(CameraPhase.viewing);
    case 'denied':
      camera.phase(CameraPhase.idle, failure: CameraFailure.denied);
    case 'permission':
      camera.phase(CameraPhase.idle, failure: CameraFailure.permissionDenied);
    case 'busy':
      camera.phase(CameraPhase.idle, failure: CameraFailure.busy);
    case 'revoked':
      camera.phase(CameraPhase.viewing, texture: 1);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      camera.phase(CameraPhase.idle, failure: CameraFailure.revoked);
    case 'notfound':
      camera.phase(CameraPhase.idle, failure: CameraFailure.notFound);
    case 'policy':
      camera.phase(CameraPhase.idle, failure: CameraFailure.policyDisabled);
    case 'closed':
      camera.phase(CameraPhase.idle);
  }
}

// Windows sessions --------------------------------------------------------------

final _winConsole = WindowsSessionCandidate(
  id: 1,
  key: 'console-1',
  kind: WindowsSessionKind.console,
  connection: WindowsSessionConnection.active,
  username: r'EXAMPLE\alex',
  logonTime: DateTime.now().subtract(const Duration(hours: 6)).toUtc(),
);
final _winRdp = WindowsSessionCandidate(
  id: 2,
  key: 'rdp-2',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.active,
  username: 'rdptest',
  logonTime: DateTime.now().subtract(const Duration(days: 1, hours: 3)).toUtc(),
);
final _winGone = WindowsSessionCandidate(
  id: 3,
  key: 'rdp-3',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.disconnected,
  username: r'EXAMPLE\olduser',
  logonTime: DateTime.now().subtract(const Duration(days: 2)).toUtc(),
);
const _winLogin = WindowsSessionCandidate(
  id: 4,
  key: 'console-4',
  kind: WindowsSessionKind.console,
  connection: WindowsSessionConnection.active,
);

WindowsSessionCandidate _disconnected(WindowsSessionCandidate c) => WindowsSessionCandidate(
  id: c.id,
  key: c.key,
  kind: c.kind,
  connection: WindowsSessionConnection.disconnected,
  username: c.username,
  logonTime: c.logonTime,
);

/// The sessions of a Windows computer in the state of KD_PREVIEW_WINSESSION.
WindowsSessionsState _windowsStateFor(String preset) {
  final all = [_winConsole, _winRdp, _winGone];
  return switch (preset) {
    'choosing-login' => WindowsSessionsState(
      WindowsSessionPhase.choosing,
      candidates: [_winLogin, _winRdp],
    ),
    'rdp' || 'ended' => WindowsSessionsState(
      WindowsSessionPhase.active,
      candidates: all,
      current: _winRdp,
    ),
    'console' => WindowsSessionsState(
      WindowsSessionPhase.active,
      candidates: all,
      current: _winConsole,
    ),
    'disconnected' => WindowsSessionsState(
      WindowsSessionPhase.disconnected,
      candidates: [_winConsole, _disconnected(_winRdp), _winGone],
      current: _disconnected(_winRdp),
    ),
    'preparing' => WindowsSessionsState(
      WindowsSessionPhase.unavailable,
      candidates: all,
      current: _winRdp,
    ),
    _ => WindowsSessionsState(WindowsSessionPhase.choosing, candidates: all),
  };
}

/// A mock session of a Windows computer with several sessions, which the preview
/// sets by hand.
class _WindowsPreviewSession extends MockRemoteSession {
  _WindowsPreviewSession(this._windows)
    : super(
        options: const MockOptions(),
        sessionId: 'preview-windows',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );

  WindowsSessionsState _windows;
  final _windowsChanges = StreamController<WindowsSessionsState>.broadcast();

  @override
  WindowsSessionsState get windowsSessions => _windows;

  @override
  Stream<WindowsSessionsState> get windowsSessionChanges => _windowsChanges.stream;

  void show(WindowsSessionsState state) {
    _windows = state;
    _windowsChanges.add(state);
  }

  @override
  Future<void> selectWindowsSession(WindowsSessionCandidate candidate) async => show(
    WindowsSessionsState(
      WindowsSessionPhase.active,
      candidates: _windows.candidates,
      current: candidate,
    ),
  );
}

/// What KD_PREVIEW_WINSESSION does after the window appeared: `ended` ends the
/// session the way a sign-out does.
Future<void> _driveWindows(_WindowsPreviewSession session, String preset) async {
  if (preset != 'ended') return;
  await Future<void>.delayed(const Duration(milliseconds: 2800));
  session.mockEndSession(KdErrorCode.windowsSessionEnded);
}

/// A mock session of a Windows computer whose administrator-mode state the
/// preview sets by hand.
class _ElevationPreviewSession extends MockRemoteSession {
  _ElevationPreviewSession()
    : super(
        options: const MockOptions(),
        sessionId: 'preview-elevation',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );

  ElevationState _state = const ElevationState(ElevationPhase.available, portable: true);
  final _changes = StreamController<ElevationState>.broadcast();

  @override
  ElevationState get elevationState => _state;

  @override
  Stream<ElevationState> get elevationChanges => _changes.stream;

  @override
  bool get canRequestElevation => switch (_state.phase) {
    ElevationPhase.available || ElevationPhase.rejected || ElevationPhase.failed => true,
    _ => false,
  };

  @override
  Future<void> requestElevation() async => show(ElevationPhase.waitingApproval);

  void show(ElevationPhase phase, {String? reason}) {
    _state = ElevationState(phase, portable: true, reason: reason);
    _changes.add(_state);
  }
}

/// Sets the request of an [_ElevationPreviewSession] to KD_PREVIEW_ELEVATE,
/// a few seconds after the window appeared.
Future<void> _driveElevation(RemoteSession session, String name) async {
  if (session is! _ElevationPreviewSession) return;
  await Future<void>.delayed(const Duration(milliseconds: 2200));
  final reason = Platform.environment['KD_PREVIEW_ELEVATE_REASON'] ?? 'uac_cancelled';
  switch (name) {
    case 'waiting':
      session.show(ElevationPhase.waitingApproval);
    case 'working':
      session.show(ElevationPhase.elevating);
    case 'reconnecting':
      session.show(ElevationPhase.reconnecting);
    case 'admin':
      session.show(ElevationPhase.administrator);
    case 'rejected':
      session.show(ElevationPhase.rejected);
    case 'failed':
      session.show(ElevationPhase.failed, reason: reason);
  }
}

/// Gives the main window the size of KD_PREVIEW_SIZE, once it is there.
Future<void> _resizeWindow() async {
  final size = RegExp(r'^(\d+)x(\d+)$').firstMatch(Platform.environment['KD_PREVIEW_SIZE'] ?? '');
  if (size == null) return;
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  final ws = Workspace.instance;
  await ws.host.setContentSize(
    ws.mainWindow.viewId,
    Size(double.parse(size.group(1)!), double.parse(size.group(2)!)),
  );
}

/// Turns annotation on and puts marks on it as KD_PREVIEW_ANNOTATE says, a few
/// seconds after the window appeared. The marks are made the way a drag makes
/// them, so the preview shows what a user would see.
Future<void> _driveAnnotation(RemoteSession session) async {
  final preset = Platform.environment['KD_PREVIEW_ANNOTATE'];
  if (preset == null || session is! MockRemoteSession) return;
  await Future<void>.delayed(const Duration(milliseconds: 2200));
  final live = AnnotationLive.of(session);
  if (live == null) return;
  live.enter();
  if (preset == 'on') return;
  live.setFade(preset == 'fade');

  Future<void> stroke(
    AnnotationTool tool,
    AnnotationColor color,
    AnnotationThickness thickness,
    List<Offset> points,
  ) async {
    live
      ..setTool(tool)
      ..setColor(color)
      ..setThickness(thickness);
    live.beginStroke(points.first);
    for (final p in points.skip(1)) {
      live.extendStroke(p);
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    live.endStroke();
  }

  // A loose circle round something, a line under a word, an arrow, a box.
  List<Offset> ring(Offset c, double rx, double ry) => [
    for (var i = 0; i <= 40; i++)
      Offset(
        c.dx + rx * math.cos(i / 40 * 2 * math.pi + 0.5) * (1 + 0.04 * math.sin(i * 0.9)),
        c.dy + ry * math.sin(i / 40 * 2 * math.pi + 0.5),
      ),
  ];
  await stroke(
    AnnotationTool.pen,
    AnnotationColor.red,
    AnnotationThickness.medium,
    ring(const Offset(0.30, 0.42), 0.09, 0.13),
  );
  await stroke(AnnotationTool.highlighter, AnnotationColor.yellow, AnnotationThickness.medium, [
    for (var i = 0; i <= 20; i++) Offset(0.50 + i * 0.012, 0.34 + 0.004 * math.sin(i / 3)),
  ]);
  await stroke(AnnotationTool.arrow, AnnotationColor.blue, AnnotationThickness.medium, [
    const Offset(0.70, 0.70),
    const Offset(0.58, 0.52),
  ]);
  await stroke(AnnotationTool.rectangle, AnnotationColor.green, AnnotationThickness.medium, [
    const Offset(0.62, 0.20),
    const Offset(0.86, 0.46),
  ]);
  live
    ..setTool(AnnotationTool.pen)
    ..setColor(AnnotationColor.red);
  if (preset == 'draw' || preset == 'fade') return;
  await Future<void>.delayed(const Duration(milliseconds: 2500));
  switch (preset) {
    case 'cleared':
      session.simulateRemoteAnnotationClear();
    case 'closed':
      session.simulateRemoteAnnotationClosed();
    case 'revoked':
      session.simulateAnnotationRevoked();
  }
}

/// Puts the mock session into the states of KD_PREVIEW_STATE and opens the
/// dialog of KD_PREVIEW_DIALOG, a few seconds after the window appeared.
Future<void> _driveAssistance(RemoteSession session) async {
  final env = Platform.environment;
  final states = (env['KD_PREVIEW_STATE'] ?? '').split(',').where((e) => e.isNotEmpty).toSet();
  final dialog = env['KD_PREVIEW_DIALOG'];
  if ((states.isEmpty && dialog == null) || session is! MockRemoteSession) return;
  await Future<void>.delayed(const Duration(milliseconds: 2500));
  final view = SessionViewState.of(session);
  if (states.contains('privacy')) {
    await session.setPrivacy(enabled: true, blockLocalInput: true);
  }
  if (states.contains('recording')) {
    final home = await session.files.localHome();
    await session.startRecording('$home/Downloads/KubeDesk/Office-PC-20261116-103000.webm');
  }
  if (states.contains('policy')) session.simulateRecordingPolicy();
  if (states.contains('viewonly')) await session.setViewOnly(true);
  if (states.contains('revoked')) {
    session.simulatePermissions(
      SessionPermission.values.toSet().difference({
        SessionPermission.audio,
        SessionPermission.clipboardRead,
        SessionPermission.clipboardWrite,
        SessionPermission.fileRead,
        SessionPermission.fileWrite,
      }),
    );
  }
  if (states.contains('hostviewonly')) {
    session.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.input));
  }
  if (states.contains('stalled')) {
    session.simulateLinkStalled(since: DateTime.now().subtract(const Duration(seconds: 9)));
  }
  if (states.contains('reconnecting')) session.simulateLinkReconnecting(attempt: 2);
  if (states.contains('secure-desktop')) {
    session.simulateHostInputIssue(HostInputIssue.secureDesktop);
  }
  if (states.contains('accessibility')) {
    session.simulateHostInputIssue(HostInputIssue.accessibilityMissing);
  }
  if (states.contains('elevated')) session.simulateHostInputIssue(HostInputIssue.elevatedWindow);
  if (states.contains('injection')) session.simulateHostInputIssue(HostInputIssue.injectionFailed);
  if (states.contains('second-display')) await session.selectDisplay(2);
  if (states.contains('chat')) session.simulateRemoteChat('Could you scroll down a little?');
  if (states.contains('restart')) {
    view.restartRequested = true;
    session.mockRestartGate = Completer<void>().future;
    unawaited(session.power(RemotePowerAction.restart, reconnect: true));
  }
  if (dialog == null) return;
  await Future<void>.delayed(const Duration(milliseconds: 600));
  final context = _findPage();
  if (context == null) return;
  final assist = SessionAssistLive(session);
  final home = await session.files.localHome();
  if (!context.mounted) return;
  switch (dialog) {
    case 'record':
      await showRecordingDialog(context, session: session, assist: assist, view: view);
    case 'folder':
      await showFolderPicker(context, files: session.files, start: home);
    case 'power-restart' || 'power-lock' || 'power-logout':
      await showPowerConfirmation(
        context,
        assistance: session,
        view: view,
        action: switch (dialog) {
          'power-lock' => RemotePowerAction.lock,
          'power-logout' => RemotePowerAction.logout,
          _ => RemotePowerAction.restart,
        },
      );
  }
}

BuildContext? _findPage() {
  BuildContext? found;
  void visit(Element e) {
    if (found != null) return;
    if (e.widget is SessionPage) {
      found = e;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

RenderBox? _findVideoBox() {
  RenderBox? found;
  void visit(Element e) {
    if (found != null) return;
    if (e.widget is RemoteVideoView) {
      final ro = e.renderObject;
      if (ro is RenderBox) found = ro;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

/// Posts real mouse events (through the native window layer, so they travel
/// the whole embedder path) at known remote pixels and checks that the mock
/// session received the same pixels.
Future<void> _script(
  RemoteSession session, {
  required SessionViewState view,
}) async {
  void log(String m) => debugPrint('PREVIEW $m');
  Future<void> pause([int ms = 150]) => Future<void>.delayed(Duration(milliseconds: ms));
  // Scripted states (KD_PREVIEW_STATE) are applied after 2.5 s: wait for them.
  await pause((Platform.environment['KD_PREVIEW_STATE'] ?? '').isEmpty ? 2500 : 4500);
  final ws = Workspace.instance;
  final host = ws.host;
  if (host is! NativeWindowHost) return;
  final viewId = ws.mainWindow.viewId;
  var failures = 0;

  final clickName = Platform.environment['KD_PREVIEW_CLICK'];
  if (clickName == 'picture' || clickName == 'hover') {
    final box = _findVideoBox();
    if (box == null) {
      log('FAIL no picture');
      return;
    }
    final center = box.localToGlobal(box.size.center(Offset.zero));
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(center);
    await host.debugMouse('move', viewId, at);
    await pause();
    if (clickName == 'picture') {
      await host.debugMouse('down', viewId, at);
      await pause();
      await host.debugMouse('up', viewId, at);
    }
    log('HOLD ${clickName}ed');
    await pause(15000);
    return;
  }
  if (clickName != null) {
    final icon = switch (clickName) {
      'display' => Icons.desktop_windows_outlined,
      'scale' => Icons.fit_screen_outlined,
      'quality' => Icons.speed_rounded,
      'more' => Icons.more_horiz_rounded,
      'audio' => Icons.volume_off_rounded,
      'voice' => Icons.mic_outlined,
      'privacy' => Icons.hide_image_outlined,
      'winbadge' => Icons.unfold_more_rounded,
      _ => Icons.info_outline_rounded,
    };
    RenderBox? box;
    void visit(Element e) {
      if (box != null) return;
      final w = e.widget;
      if (w is Icon && w.icon == icon) {
        final ro = e.renderObject;
        if (ro is RenderBox) box = ro;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final b = box;
    if (b == null) {
      log('FAIL no toolbar icon for $clickName');
      return;
    }
    final center = b.localToGlobal(b.size.center(Offset.zero));
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(center);
    await host.debugMouse('down', viewId, at);
    await pause();
    await host.debugMouse('up', viewId, at);
    final second = Platform.environment['KD_PREVIEW_CLICK2'];
    if (second != null) {
      // Then the text of an entry that the first click opened.
      await pause(700);
      RenderBox? entry;
      void find(Element e) {
        if (entry != null) return;
        final w = e.widget;
        if (w is Text && w.data == second) {
          final ro = e.renderObject;
          if (ro is RenderBox) entry = ro;
          return;
        }
        e.visitChildren(find);
      }

      WidgetsBinding.instance.rootElement?.visitChildren(find);
      final target = entry;
      if (target == null) {
        log('FAIL no entry "$second"');
      } else {
        final c2 = target.localToGlobal(target.size.center(Offset.zero));
        final at2 = (await host.snapshot()).byViewId(viewId)!.toScreen(c2);
        await host.debugMouse('down', viewId, at2);
        await pause();
        await host.debugMouse('up', viewId, at2);
      }
    }
    log('HOLD clicked-$clickName');
    await pause(15000);
    return;
  }

  Future<Offset> screenPointOf(Offset remote) async {
    final box = _findVideoBox()!;
    final display = session.currentDisplays.firstWhere(
      (d) => d.id == session.activeDisplayId,
    );
    final layout = VideoLayout.compute(
      remote: Size(display.width.toDouble(), display.height.toDouble()),
      viewport: box.size,
      mode: view.scaleMode,
    );
    final local = box.localToGlobal(layout.toCanvas(remote));
    final snap = await host.snapshot();
    return snap.byViewId(viewId)!.toScreen(local);
  }

  Future<void> check(String what, Offset want) async {
    await pause(300);
    final got = session.currentCursor.position;
    final ok = (got - want).distance <= 1.5;
    if (!ok) failures++;
    log(
      '${ok ? 'PASS' : 'FAIL'} $what want=${want.dx.round()},${want.dy.round()} got=${got.dx.round()},${got.dy.round()}',
    );
  }

  // 1. A click lands on the remote pixel under the pointer.
  for (final p in const [
    Offset(480, 270),
    Offset(1500, 800),
    Offset(100, 900),
  ]) {
    final at = await screenPointOf(p);
    await host.debugMouse('down', viewId, at);
    await pause();
    await host.debugMouse('up', viewId, at);
    await check('click', p);
  }

  // 2. A drag ends at the remote pixel under the pointer and holds the button.
  final from = await screenPointOf(const Offset(300, 400));
  final to = await screenPointOf(const Offset(900, 600));
  await host.debugMouse('down', viewId, from);
  for (var i = 1; i <= 10; i++) {
    await host.debugMouse('drag', viewId, Offset.lerp(from, to, i / 10)!);
    await pause(40);
  }
  log('HOLD drag-held');
  await pause(1500);
  await check('drag end', const Offset(900, 600));
  await host.debugMouse('up', viewId, to);
  await pause(600);
  log('HOLD after-drag');
  await pause(2500);
  log('DONE failures=$failures');
}
