import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

import '../api/app_view.dart';
import '../api/app_view_activity.dart';
import '../api/app_view_windows.dart';
import '../api/assistance.dart';
import '../api/collaboration.dart';
import '../api/display.dart';
import '../api/elevation.dart';
import '../api/errors.dart';
import '../api/game_mode.dart';
import '../api/group_chat.dart';
import '../api/models.dart';
import '../api/second_screen.dart';
import '../api/session.dart';
import '../api/video_codec.dart';
import '../api/windows_sessions.dart';
import '../api/workspace.dart';
import 'mock_annotation.dart';
import 'mock_app_window.dart';
import 'mock_assistance.dart';
import 'mock_collaboration.dart';
import 'mock_demo.dart';
import 'mock_demo_desktop.dart';
import 'mock_desktop.dart';
import 'mock_elevation.dart';
import 'mock_files.dart';
import 'mock_group_chat.dart';
import 'mock_options.dart';
import 'mock_second_screen.dart';
import 'mock_social.dart';
import 'mock_tunnel.dart';
import 'mock_workspace.dart';

/// Fake remote-control session. Everything about it is procedural: the screen
/// is a generated desktop that reacts to the input it receives.
///
/// Frame images: the session owns every image it emits on [frames] and
/// disposes an image only after the next frame replaced it plus one more
/// frame. Consumers must never dispose them and should paint
/// [latestFrame] instead of retaining an event's image.
class MockRemoteSession
    with MockSessionAssistance, MockSessionAnnotation, MockSessionTunnel
    implements
        RemoteSession,
        SessionHealth,
        SessionCollaborationProvider,
        SessionGroupChatProvider,
        SessionWorkspaceAccess,
        SessionCursorFollowAccess,
        SessionBackgroundAccess,
        SessionInputMethodAccess,
        SessionGameModeAccess,
        SecondScreenPenAccess,
        SessionVideoCodecAccess,
        SessionElevationAccess,
        SessionWindowsAccess,
        SessionDisplayAccess,
        MatchWindowAccess,
        AppViewAccess,
        AppViewWindowsAccess,
        AppViewActivityAccess {
  final MockSessionCollaboration? _customCollaboration;
  late final mockCollaboration =
      (_customCollaboration ??
            MockSessionCollaboration(
              viewerName: viewerName,
              platform: CollaborationPlatform.values.byName(
                options.platform == DevicePlatform.unknown ? 'unknown' : options.platform.name,
              ),
              canInput: grantedPermissions.contains(SessionPermission.input),
              onPower: (action, reconnect) => power(action, reconnect: reconnect),
            ))
        ..onDisconnect = (id) {
          if (_matchWindowOccupant == id) simulateMatchWindowOccupancy(null);
          if (_appViewOccupant == id) simulateAppViewOccupancy(null);
        };

  @override
  SessionCollaborationAccess get sessionCollaboration => mockCollaboration;

  late final mockGroupChat = MockGroupChat(
    () => mockCollaboration.state,
    granted: grantedPermissions.contains(SessionPermission.chat),
  );

  @override
  SessionGroupChatAccess get sessionGroupChatAccess => mockGroupChat;

  /// The session owns an injected [collaboration] and disposes it on close.
  MockRemoteSession({
    required this.options,
    required this.sessionId,
    required this.peerId,
    required this.peerName,
    this.viewerName = 'You',
    this.passwordSaved = false,
    this.peerPlatform = DevicePlatform.linux,
    this.supportsPen = false,
    VideoCodec preferredVideoCodec = VideoCodec.auto,
    this._quality = QualityPreset.auto,
    this._keyboardMode = KeyboardMode.mapped,
    this._macShortcutMapping = true,
    this._viewOnly = false,
    SessionState initialState = const SessionState(SessionStateKind.connected),
    MockFileSystem? localFileSystem,
    MockSessionCollaboration? collaboration,
    Map<String, int>? workspaceZoomPreferences,
    math.Random? random,
  }) : _customCollaboration = collaboration,
       _preferredVideoCodec = preferredVideoCodec,
       _currentState = initialState,
       _random = random ?? math.Random(),
       sas = _sasFor(sessionId),
       _scene = DesktopScene(size: const ui.Size(1920, 1080), displayIndex: 0),
       clipboard = MockClipboardSync(
         appManaged:
             options.platform == DevicePlatform.android || options.platform == DevicePlatform.ios,
       ),
       chat = MockChat(options: options) {
    files = MockFileTransfer(
      options: options,
      local: localFileSystem ?? _fileSystemFor(options.platform),
      remote: _fileSystemFor(peerPlatform),
      random: _random,
    );
    if (options.demoData == null) _clock.start();
    _directRoute = options.directRoute;
    _resetMouse();
    _syncInputSource();
    if (options.workspaceSupported) {
      _newWorkspace = () => MockWorkspace(
        () => !_viewOnly,
        options.workspaceClipboardWrite,
        () {
          if (_frames.hasListener) _renderFrame();
        },
        zoomPreferences: workspaceZoomPreferences ?? {},
        terminalIdentifier: peerPlatform == DevicePlatform.windows
            ? 'windowsterminal.exe'
            : 'com.apple.Terminal',
        virtualDisplay: options.workspaceVirtualDisplay,
        virtualDisplayFails: options.workspaceVirtualDisplayFails,
        demoChinese: options.demoData?.chinese,
        paintDemoWindow: options.demoData == null ? null : _paintDemoWindow,
      );
      _workspace = _newWorkspace();
    }

    final defaults =
        options.platform == DevicePlatform.android || options.platform == DevicePlatform.ios
        ? const [VideoCodec.h264, VideoCodec.vp9]
        : const [VideoCodec.vp9, VideoCodec.hevc, VideoCodec.h264];
    _initialVideoCodec = defaults.contains(preferredVideoCodec)
        ? preferredVideoCodec
        : defaults.first;
    _activeVideoCodec = _initialVideoCodec;
    final desktop = switch (options.platform) {
      DevicePlatform.windows || DevicePlatform.macos || DevicePlatform.linux => true,
      _ => false,
    };
    final peerDesktop = switch (peerPlatform) {
      DevicePlatform.windows || DevicePlatform.macos || DevicePlatform.linux => true,
      _ => false,
    };
    _gameMode = ValueNotifier(
      GameModeStatus(
        supported: desktop && peerDesktop,
        relativeMouseSupported: desktop && options.platform != DevicePlatform.linux && peerDesktop,
      ),
    );
    availableVideoCodecs = List.unmodifiable([
      _initialVideoCodec,
      ...defaults.where((codec) => codec != _initialVideoCodec),
    ]);
    _stats = _baseStats();
    if (_matchWindowSupported && options.matchWindowOccupantName != null) {
      final occupant = mockCollaboration.simulateJoin(
        options.matchWindowOccupantName!,
      );
      if (options.matchWindowOccupantHoldsControl) {
        mockCollaboration.simulateHolder(occupant);
      } else if (grantedPermissions.contains(SessionPermission.input)) {
        mockCollaboration.simulateHolder(mockCollaboration.state.selfId);
      }
      simulateMatchWindowOccupancy(occupant);
    }
    if (_appViewSupported && options.appView.occupantName != null) {
      final occupant = mockCollaboration.simulateJoin(options.appView.occupantName!);
      if (options.appView.occupantHoldsControl) {
        mockCollaboration.simulateHolder(occupant);
      } else if (grantedPermissions.contains(SessionPermission.input)) {
        mockCollaboration.simulateHolder(mockCollaboration.state.selfId);
      }
      simulateAppViewOccupancy(occupant);
    }
    if (options.animate) {
      _statsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _tickStats(),
      );
      if (options.remoteCursorMoves) setRemoteCursorMotion(true);
    }
    _terminal('session started with $peerName');
  }

  @override
  final MockOptions options;
  @override
  final bool passwordSaved;
  @override
  final DevicePlatform peerPlatform;
  late final VideoCodec _initialVideoCodec;
  late VideoCodec _activeVideoCodec;
  VideoCodec _preferredVideoCodec;

  @override
  late final List<VideoCodec> availableVideoCodecs;

  @override
  VideoCodec get preferredVideoCodec => _preferredVideoCodec;

  @override
  bool get supportsVideoCodecSwitch => options.videoCodecSwitch;

  @override
  Future<VideoCodecSwitchResult> setPreferredVideoCodec(VideoCodec codec) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!grantedPermissions.contains(SessionPermission.view)) {
      throw const KdError('permission_denied', 'View permission was revoked');
    }
    _preferredVideoCodec = codec;
    if (!supportsVideoCodecSwitch) return VideoCodecSwitchResult.nextConnection;
    final requested = codec == VideoCodec.auto ? _initialVideoCodec : codec;
    if (requested != _activeVideoCodec && availableVideoCodecs.contains(requested)) {
      _activeVideoCodec = requested;
      mockSplitRecording(
        requested == VideoCodec.h264 || requested == VideoCodec.hevc ? 'mp4' : 'webm',
      );
      _setStats(_baseStats());
    }
    return VideoCodecSwitchResult.sent;
  }

  late final MockWorkspace Function() _newWorkspace;
  MockWorkspace? _workspace;
  final _elevationChanges = StreamController<ElevationState>.broadcast();
  final _windowsChanges = StreamController<WindowsSessionsState>.broadcast();
  late WindowsSessionsState _windows =
      peerPlatform == DevicePlatform.windows && options.windowsSessionSelection
      ? WindowsSessionsState(
          WindowsSessionPhase.choosing,
          candidates: List.unmodifiable([
            const WindowsSessionCandidate(
              id: 1,
              key: '1',
              kind: WindowsSessionKind.console,
              connection: WindowsSessionConnection.active,
            ),
            WindowsSessionCandidate(
              id: 2,
              key: '2',
              kind: WindowsSessionKind.rdp,
              connection: WindowsSessionConnection.active,
              username: 'EXAMPLE\\rdp-user',
              logonTime: DateTime.utc(2025, 1, 1),
            ),
          ]),
        )
      : const WindowsSessionsState(WindowsSessionPhase.unsupported);

  @override
  WindowsSessionsState get windowsSessions => _windows;

  @override
  Stream<WindowsSessionsState> get windowsSessionChanges => _windowsChanges.stream;

  bool get _windowsDesktopReady =>
      !_windows.supported || _windows.phase == WindowsSessionPhase.active;

  @override
  Future<void> selectWindowsSession(WindowsSessionCandidate candidate) async {
    if (_closed) throw const KdError('closed', 'The remote session has closed');
    if (!_windows.supported) {
      throw const KdError(
        'unsupported',
        'Windows session selection is unavailable',
      );
    }
    final target = _windows.candidates
        .where((item) => item.id == candidate.id && item.key == candidate.key)
        .firstOrNull;
    if (target == null) {
      throw const KdError('stale', 'The Windows login has changed');
    }
    if (!target.selectable) {
      throw const KdError(
        'disconnected',
        'The Windows session is disconnected',
      );
    }
    if (_windows.current?.key == target.key) return;
    await releaseAllKeys();
    await _workspace?.leave();
    if (_closed) return;
    _setWindows(
      WindowsSessionsState(
        WindowsSessionPhase.active,
        candidates: _windows.candidates,
        current: target,
      ),
    );
    if (_frames.hasListener) _renderFrame();
  }

  /// Changes the selected RDP client's connection without ending its login.
  void simulateRdpConnection({required bool connected}) {
    if (_closed || !_windows.supported) return;
    final candidates = _windows.candidates
        .map(
          (candidate) => candidate.kind != WindowsSessionKind.rdp
              ? candidate
              : WindowsSessionCandidate(
                  id: candidate.id,
                  key: candidate.key,
                  kind: candidate.kind,
                  connection: connected
                      ? WindowsSessionConnection.active
                      : WindowsSessionConnection.disconnected,
                  username: candidate.username,
                  logonTime: candidate.logonTime,
                ),
        )
        .toList(growable: false);
    final current = candidates
        .where((candidate) => candidate.key == _windows.current?.key)
        .firstOrNull;
    if (!connected && current?.kind == WindowsSessionKind.rdp) {
      _keysDown.clear();
      unawaited(_workspace?.leave());
    }
    _setWindows(
      WindowsSessionsState(
        current == null
            ? WindowsSessionPhase.choosing
            : current.selectable
            ? WindowsSessionPhase.active
            : WindowsSessionPhase.disconnected,
        candidates: List.unmodifiable(candidates),
        current: current,
      ),
    );
    if (_frames.hasListener) _renderFrame();
  }

  /// Ends the selected Windows login and reports the corresponding close reason.
  void simulateWindowsLogoff() {
    if (_windows.current != null) _finish(KdErrorCode.windowsSessionEnded);
  }

  void _setWindows(WindowsSessionsState state) {
    _windows = state;
    _windowsChanges.add(state);
  }

  late ElevationState _elevationState = switch (options.elevationOutcome) {
    _ when peerPlatform != DevicePlatform.windows => const ElevationState(
      ElevationPhase.unavailable,
    ),
    MockElevationOutcome.unavailable => const ElevationState(
      ElevationPhase.unavailable,
    ),
    MockElevationOutcome.alreadyAdministrator => const ElevationState(
      ElevationPhase.administrator,
      portable: true,
    ),
    _ => const ElevationState(ElevationPhase.available, portable: true),
  };

  @override
  ElevationState get elevationState => _elevationState;

  @override
  Stream<ElevationState> get elevationChanges => _elevationChanges.stream;

  @override
  bool get canRequestElevation =>
      !_closed &&
      !_viewOnly &&
      switch (_elevationState.phase) {
        ElevationPhase.available || ElevationPhase.rejected || ElevationPhase.failed => true,
        _ => false,
      };

  void _elevation(ElevationPhase phase, {String? reason}) {
    if (_closed) return;
    _elevationState = ElevationState(phase, portable: true, reason: reason);
    _elevationChanges.add(_elevationState);
  }

  @override
  Future<void> requestElevation() async {
    if (!canRequestElevation) {
      throw const KdError('unavailable', 'Administrator mode is unavailable');
    }
    _elevation(ElevationPhase.waitingApproval);
    await mockWait(options.stepDelay);
    if (_closed) return;
    if (options.elevationOutcome == MockElevationOutcome.rejected) {
      _elevation(ElevationPhase.rejected);
      return;
    }
    _elevation(ElevationPhase.elevating);
    await mockWait(options.stepDelay);
    if (_closed) return;
    final reason = elevationFailure(options.elevationOutcome);
    if (reason != null) {
      _elevation(ElevationPhase.failed, reason: reason);
      return;
    }
    _elevation(ElevationPhase.reconnecting);
    _setState(const SessionState(SessionStateKind.connecting));
    await mockWait(options.stepDelay);
    if (_closed) return;
    _elevation(ElevationPhase.administrator);
    _setState(const SessionState(SessionStateKind.connected));
  }

  @override
  SessionWorkspace? get workspace => _workspace;

  @override
  bool get mockAnnotationSupported =>
      {
        DevicePlatform.macos,
        DevicePlatform.windows,
        DevicePlatform.linux,
      }.contains(options.platform) &&
      {DevicePlatform.macos, DevicePlatform.windows}.contains(peerPlatform);
  @override
  bool get mockAnnotationGranted => grantedPermissions.contains(SessionPermission.annotation);
  @override
  bool isMockAnnotationDisplay(int id) => _displayList.any((display) => display.id == id);
  @override
  bool get mockSharedAnnotationSupported =>
      {DevicePlatform.macos, DevicePlatform.windows, DevicePlatform.linux}.contains(peerPlatform);
  @override
  CollaborationState get mockAnnotationCollaboration => mockCollaboration.state;

  /// Simulates a grant change while keeping all other permissions intact.
  void simulateAnnotationRevoked() =>
      simulatePermissions(grantedPermissions.difference({SessionPermission.annotation}));

  @override
  bool get supportsMockPrivacy => peerPlatform == DevicePlatform.windows;
  @override
  bool get mockAnimated => options.animate;
  @override
  Duration get mockRestartDelay =>
      options.animate ? const Duration(seconds: 6) : const Duration(milliseconds: 20);
  @override
  void mockEndSession(String reason) => _finish(reason);
  final math.Random _random;

  @override
  final String sessionId;
  @override
  final String peerId;
  @override
  final String peerName;
  final String viewerName;
  @override
  final String sas;
  @override
  final MockClipboardSync clipboard;
  @override
  final MockChat chat;
  @override
  late final MockFileTransfer files;

  late final List<RemoteDisplay> _displayList = [
    RemoteDisplay(
      id: 1,
      name: _displayName(1),
      width: 1920,
      height: 1080,
      primary: true,
      kind: RemoteDisplayKind.physical,
    ),
    RemoteDisplay(
      id: 2,
      name: _displayName(2),
      width: 1440,
      height: 900,
      x: 1920,
      kind: RemoteDisplayKind.physical,
    ),
  ];

  /// The public demonstration names its displays in the selected language.
  String _displayName(int number) =>
      options.demoData?.chinese == true ? '显示器 $number' : 'Display $number';

  MockFileSystem _fileSystemFor(DevicePlatform platform) => switch (options.demoData) {
    final demo? => MockFileSystem.demo(
      _flavorFor(platform),
      chinese: demo.chinese,
      now: options.now(),
      user: switch (platform) {
        DevicePlatform.windows || DevicePlatform.linux => MockDemo.leo.username,
        _ => MockDemo.mia.username,
      },
    ),
    null => MockFileSystem.seeded(_flavorFor(platform)),
  };

  static MockFsFlavor _flavorFor(DevicePlatform p) => switch (p) {
    DevicePlatform.windows => MockFsFlavor.windows,
    DevicePlatform.macos => MockFsFlavor.mac,
    _ => MockFsFlavor.linux,
  };

  static String _sasFor(String id) {
    var h = 0x811c9dc5;
    for (final c in id.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    String b(int shift) => ((h >> shift) & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase();
    return '${b(16)}-${b(8)}-${b(0)}';
  }

  // State ------------------------------------------------------------------

  final StreamController<SessionState> _stateController = StreamController.broadcast();
  SessionState _currentState;
  bool _closed = false;

  @override
  Stream<SessionState> get state => _stateController.stream;
  @override
  SessionState get currentState => _currentState;

  void _setState(SessionState s) {
    if (_currentState == s) return;
    _currentState = s;
    if (!_stateController.isClosed) _stateController.add(s);
  }

  // Stats ------------------------------------------------------------------

  final StreamController<SessionStats> _statsController = StreamController.broadcast();
  late SessionStats _stats;
  Timer? _statsTimer;
  LinkPath? _relay;
  bool get _degraded => _relay != null;
  late DirectRoute _directRoute;
  int _bytesSent = 1800;
  int _bytesReceived = 64000;
  final List<int> _frameTimes = [];

  @override
  Stream<SessionStats> get stats => _statsController.stream;
  @override
  SessionStats get currentStats => _stats;

  SessionStats _baseStats() {
    final codec = _activeVideoCodec == VideoCodec.hevc
        ? 'H265'
        : _activeVideoCodec.name.toUpperCase();
    final ordinaryKbps = switch (_quality.kind) {
      QualityKind.speed => 2200,
      QualityKind.balanced => 3800,
      QualityKind.quality => 5800,
      QualityKind.custom => _quality.kbps ?? 4000,
      QualityKind.auto => 4200,
    };
    final ordinaryFps = _quality.kind == QualityKind.custom
        ? (_quality.fps ?? 30).toDouble()
        : options.frameRate.toDouble();
    final game = _gameMode.value;
    final kbps = game.enabled ? game.maxBitrateKbps : ordinaryKbps;
    final fps = game.enabled ? game.targetFps.toDouble() : ordinaryFps;
    if (_degraded) {
      return SessionStats(
        fps: fps * 0.4,
        bitrateKbps: (kbps * 0.25).round(),
        rttMs: 180,
        path: _relay!,
        bytesSent: _bytesSent,
        bytesReceived: _bytesReceived,
        codec: codec,
        decodeMs: 3.4,
      );
    }
    return SessionStats(
      fps: fps,
      bitrateKbps: kbps,
      rttMs: _directRoute == DirectRoute.lan ? 12 : 36,
      directRoute: _directRoute,
      bytesSent: _bytesSent,
      bytesReceived: _bytesReceived,
      codec: codec,
      decodeMs: 2.1,
    );
  }

  void _tickStats() {
    if (_closed) return;
    final nowMs = _elapsed.inMilliseconds;
    _frameTimes.removeWhere((t) => nowMs - t > 1000);
    final base = _baseStats();
    final rttCenter = base.rttMs;
    final rtt = (_stats.rttMs + (_random.nextInt(9) - 4) + (rttCenter - _stats.rttMs) ~/ 6).clamp(
      _degraded ? 120 : 8,
      _degraded ? 260 : 60,
    );
    final kbps = (base.bitrateKbps * (0.55 + _random.nextDouble() * 0.9)).round().clamp(
      _degraded ? 300 : 2000,
      6000,
    );
    _bytesSent += 1536;
    _bytesReceived += kbps * 125;
    _setStats(
      SessionStats(
        fps: _frames.hasListener ? _frameTimes.length.toDouble() : _stats.fps,
        bitrateKbps: kbps,
        rttMs: rtt,
        path: base.path,
        directRoute: base.directRoute,
        bytesSent: _bytesSent,
        bytesReceived: _bytesReceived,
        codec: base.codec,
        decodeMs: base.decodeMs + _random.nextDouble() * 0.6,
      ),
    );
  }

  void _setStats(SessionStats s) {
    _stats = s;
    if (!_statsController.isClosed) _statsController.add(s);
  }

  /// Switches to a slow relayed link with high latency.
  void simulateStatsDegrade({bool webSocket = true}) {
    _relay = webSocket ? LinkPath.relayWs : LinkPath.relayQuic;
    _setStats(_baseStats());
  }

  /// Switches the simulated viewer to an overlay direct path.
  void simulateStatsOverlay() => simulateDirectRoute(DirectRoute.overlay);

  /// Moves the simulated session to a direct path of the given [route].
  void simulateDirectRoute(DirectRoute route) {
    _relay = null;
    _directRoute = route;
    _setStats(_baseStats());
  }

  // Displays ---------------------------------------------------------------

  final StreamController<List<RemoteDisplay>> _displaysController = StreamController.broadcast();
  final StreamController<int?> _activeDisplayController = StreamController.broadcast();
  int _activeIndex = 0;
  int _nextVirtualDisplayId = 3;
  int _nextVirtualDisplayOrdinal = 1;
  int? _virtualDisplayId;
  List<int> _subscribed = const [1];
  final _subscriptionChanges = StreamController<List<int>>.broadcast();
  final _virtualAvailability = StreamController<bool>.broadcast();
  final _displayFailures = StreamController<DisplayStreamFailure>.broadcast();
  final _displayRecoveries = StreamController<int>.broadcast();
  final _displayFrames = <int, _MockDisplayFrames>{};
  bool get _desktopViewer => {
    DevicePlatform.macos,
    DevicePlatform.windows,
    DevicePlatform.linux,
  }.contains(options.platform);
  bool get _virtualDisplaySupported => _desktopViewer && peerPlatform == DevicePlatform.macos;

  @override
  bool get supportsMultipleDisplays => _desktopViewer && options.multiDisplay;
  @override
  bool get canAddVirtualDisplay =>
      !_closed &&
      _virtualDisplaySupported &&
      options.remoteVirtualDisplays &&
      _virtualDisplayId == null &&
      grantedPermissions.contains(SessionPermission.input);
  @override
  Stream<bool> get virtualDisplayAvailabilityChanges => _virtualAvailability.stream;
  @override
  List<int> get subscribedDisplayIds => _subscribed;
  @override
  Stream<List<int>> get displaySubscriptionChanges => _subscriptionChanges.stream;
  @override
  int? textureIdForDisplay(int displayId) => null;
  @override
  Stream<Map<int, int>> get displayTextureChanges => const Stream.empty();
  @override
  Stream<DisplayStreamFailure> get displayFailures => _displayFailures.stream;
  @override
  Stream<int> get displayRecoveries => _displayRecoveries.stream;

  /// Reports that a display stream failed with [code].
  void simulateDisplayFailure(int displayId, String code) {
    if (!_closed) _displayFailures.add(DisplayStreamFailure(displayId, code));
  }

  /// Reports that frames have resumed for [displayId].
  void simulateDisplayRecovery(int displayId) {
    if (!_closed) _displayRecoveries.add(displayId);
  }

  _MockDisplayFrames? _source(int id) {
    if (_closed || !_subscribed.contains(id)) return null;
    final index = _displayList.indexWhere((display) => display.id == id);
    if (index < 0) return null;
    final display = _displayList[index];
    return _displayFrames.putIfAbsent(id, () {
      final scene = DesktopScene(
        size: ui.Size(display.width.toDouble(), display.height.toDouble()),
        displayIndex: index,
      );
      return _MockDisplayFrames(scene, options, () {
        final current = _displayList.indexWhere((display) => display.id == id);
        return _renderScene(_displayList[current], scene, current);
      });
    });
  }

  @override
  Stream<ui.Image>? framesForDisplay(int displayId) => _source(displayId)?.controller.stream;
  @override
  ui.Image? latestFrameForDisplay(int displayId) {
    final source = _source(displayId);
    if (source != null && source.latest == null) source.render();
    return source?.latest;
  }

  @override
  Future<void> subscribeDisplays(List<int> displayIds) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (_matchedDisplay != null && !_matchWindowMultiDisplay) return;
    final windows = _displayList
        .where(
          (display) =>
              display.kind == RemoteDisplayKind.appViewWindow && displayIds.contains(display.id),
        )
        .length;
    if (windows > 8 ||
        displayIds.length - windows > 4 ||
        displayIds.toSet().length != displayIds.length) {
      throw const KdError('invalid_argument', 'Select up to four distinct displays');
    }
    if (!supportsMultipleDisplays && displayIds.length != 1) {
      throw const KdError('unsupported', 'Multiple displays are unavailable');
    }
    if (displayIds.any((id) => !_displayList.any((display) => display.id == id))) {
      throw const KdError(KdErrorCode.notFound, 'Unknown display');
    }
    if (_workspace?.currentTarget != null) await _workspace!.leave();
    if (_closed) return;
    _setSubscriptions(displayIds);
  }

  void _setSubscriptions(List<int> ids) {
    final previous = activeDisplayId;
    _subscribed = List.unmodifiable(ids);
    for (final id in _displayFrames.keys.where((id) => !ids.contains(id)).toList()) {
      _displayFrames.remove(id)?.close();
    }
    _subscriptionChanges.add(_subscribed);
    final first = ids.firstOrNull;
    _activeIndex = first == null ? 0 : _displayList.indexWhere((display) => display.id == first);
    if (previous == first) return;
    _resetMouse();
    _activeDisplayController.add(first);
    _emitCursor();
    if (_frames.hasListener) _renderFrame();
  }

  @override
  Future<int> addVirtualDisplay({required int width, required int height}) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!_virtualDisplaySupported) {
      throw const KdError(
        'virtual_display_unsupported',
        'This host cannot create virtual displays',
      );
    }
    if (!grantedPermissions.contains(SessionPermission.input)) {
      throw const KdError('virtual_display_permission_denied', 'Input permission is required');
    }
    if (!options.remoteVirtualDisplays) {
      throw const KdError('virtual_display_disabled', 'Virtual displays are disabled on the host');
    }
    if (_virtualDisplayId != null) {
      throw const KdError(
        'virtual_display_session_limit',
        'The session already owns a virtual display',
      );
    }
    if (width < 1 || height < 1 || width > 16383 || height > 16383 || width * height > 33554432) {
      throw const KdError('virtual_display_invalid_size', 'Invalid virtual display dimensions');
    }
    final id = _nextVirtualDisplayId++;
    _virtualDisplayId = id;
    _virtualAvailability.add(false);
    final right = _displayList.last;
    _displayList.add(
      RemoteDisplay(
        id: id,
        name: options.demoData?.chinese == true ? '虚拟显示器' : 'Virtual Display',
        width: width,
        height: height,
        x: right.x + right.width,
        isVirtual: true,
        kind: RemoteDisplayKind.remoteVirtual,
        virtualOrdinal: _nextVirtualDisplayOrdinal++,
      ),
    );
    _displaysController.add(currentDisplays);
    return id;
  }

  @override
  Future<void> removeVirtualDisplay(int displayId) async {
    if (_virtualDisplayId != displayId) {
      throw const KdError('virtual_display_not_found', 'This session does not own that display');
    }
    _removeVirtualDisplay(displayId);
  }

  void _removeVirtualDisplay(int id) {
    _virtualDisplayId = null;
    if (canAddVirtualDisplay) _virtualAvailability.add(true);
    final retained = _subscribed.where((display) => display != id).toList();
    if (_subscribed.isNotEmpty && retained.isEmpty) retained.add(_displayList.first.id);
    _displayList.removeWhere((display) => display.id == id);
    _setSubscriptions(retained);
    _displaysController.add(currentDisplays);
  }

  final _matchWindowEvents = StreamController<MatchWindowState>.broadcast();
  MatchedDisplay? _matchedDisplay;
  MatchWindowSize? _matchedMode;
  String? _matchWindowFailure;
  int? _matchWindowOccupant;
  int? _matchWindowTakenOverBy;
  int? _sharedMatchDisplayId;
  int? _matchSourceId;
  List<int>? _subscriptionsBeforeMatch;
  RemoteDisplay? _primaryBeforeMatch;

  bool get _matchWindowSupported => _virtualDisplaySupported && options.matchWindowSupported;
  bool get _matchWindowMultiDisplay =>
      _matchWindowSupported && supportsMultipleDisplays && options.matchWindowMultiDisplay;

  String? get _matchWindowUnavailable {
    if (!_matchWindowSupported) return 'virtual_display_unsupported';
    if (!grantedPermissions.containsAll({
      SessionPermission.view,
      SessionPermission.input,
    })) {
      return 'virtual_display_permission_denied';
    }
    if (!options.remoteVirtualDisplays) return 'virtual_display_disabled';
    return switch (options.matchWindowFailureCode) {
      final code?
          when {
            'virtual_display_accessibility_denied',
            'virtual_display_occupied',
          }.contains(code) =>
        code,
      _ => _matchWindowOccupant == null ? null : 'virtual_display_occupied',
    };
  }

  @override
  MatchWindowState get matchWindowState {
    final unavailable = _matchWindowUnavailable;
    return MatchWindowState(
      supported: _matchWindowSupported && !_closed,
      multiDisplay: _matchWindowMultiDisplay && !_closed,
      available: !_closed && unavailable == null,
      display: _matchedDisplay,
      unavailableCode: unavailable,
      failureCode: _matchWindowFailure,
      occupantParticipantId: unavailable == 'virtual_display_occupied'
          ? _matchWindowOccupant
          : null,
      takenOverByParticipantId: _matchWindowTakenOverBy,
    );
  }

  @override
  Stream<MatchWindowState> get matchWindowChanges => _matchWindowEvents.stream;

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) async => _startMatchWindow(size);

  @override
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!_matchWindowSupported || !options.matchWindowTakeoverSupported) {
      _failMatchWindow('virtual_display_unsupported');
    }
    try {
      mockCollaboration.requireSharedAction();
    } on KdError catch (error) {
      _failMatchWindow(error.code);
    }
    return _startMatchWindow(size, takeOver: true);
  }

  MatchedDisplay _startMatchWindow(
    MatchWindowSize size, {
    bool takeOver = false,
  }) {
    final replacing = takeOver && _matchWindowOccupant != null;
    _checkMatchWindow(size, replacing: replacing);
    if (_matchedDisplay != null || _workspace?.currentTarget != null) {
      _failMatchWindow('virtual_display_session_limit');
    }
    if (!replacing && (_subscribed.isEmpty || _display.isVirtual)) {
      _failMatchWindow('virtual_display_not_found');
    }
    if (replacing) _setMatchWindowOccupant(null);
    _primaryBeforeMatch = _displayList.where((display) => display.primary).firstOrNull;
    _matchSourceId = _display.isVirtual ? _primaryBeforeMatch?.id : activeDisplayId;
    _subscriptionsBeforeMatch = _matchWindowMultiDisplay ? null : _subscribed;
    if (_primaryBeforeMatch case final primary?) {
      _displayList[_displayList.indexOf(primary)] = RemoteDisplay(
        id: primary.id,
        name: primary.name,
        width: primary.width,
        height: primary.height,
        scale: primary.scale,
        x: primary.x,
        y: primary.y,
        logicalX: primary.logicalX,
        logicalY: primary.logicalY,
        isVirtual: primary.isVirtual,
        kind: primary.kind,
        virtualOrdinal: primary.virtualOrdinal,
      );
    }
    return _setMatchedDisplay(size, _nextVirtualDisplayId++);
  }

  @override
  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size) async {
    _checkMatchWindow(size);
    final current = _matchedDisplay;
    if (current == null) _failMatchWindow('virtual_display_not_found');
    final mode = _matchedMode!;
    final rebuild =
        mode.hiDpi != size.hiDpi || size.width > mode.maxWidth || size.height > mode.maxHeight;
    return _setMatchedDisplay(
      size,
      rebuild ? _nextVirtualDisplayId++ : current.id,
    );
  }

  void _checkMatchWindow(MatchWindowSize size, {bool replacing = false}) {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (_matchWindowUnavailable case final code?
        when !replacing || code != 'virtual_display_occupied') {
      _failMatchWindow(code);
    }
    if (size.width < 320 ||
        size.height < 180 ||
        size.width.isOdd ||
        size.height.isOdd ||
        size.width > size.maxWidth ||
        size.height > size.maxHeight ||
        size.maxWidth > 16383 ||
        size.maxHeight > 16383 ||
        size.maxWidth * size.maxHeight > 33554432) {
      _failMatchWindow('virtual_display_invalid_size');
    }
    if (options.matchWindowFailureCode case final code?) _failMatchWindow(code);
  }

  Never _failMatchWindow(String code) {
    _matchWindowFailure = code;
    _matchWindowEvents.add(matchWindowState);
    throw KdError(code, 'Window matching request failed');
  }

  MatchedDisplay _setMatchedDisplay(MatchWindowSize size, int id) {
    final oldId = _matchedDisplay?.id;
    if (oldId != id) _matchedMode = size;
    _displayList.removeWhere((display) => display.id == oldId);
    final matched = MatchedDisplay(
      id: id,
      width: size.width,
      height: size.height,
      hiDpi: size.hiDpi,
    );
    _matchedDisplay = matched;
    _matchWindowFailure = null;
    _matchWindowTakenOverBy = null;
    _displayList.add(
      RemoteDisplay(
        id: id,
        name: 'Window Match',
        width: size.width,
        height: size.height,
        scale: size.hiDpi ? 2 : 1,
        primary: true,
        isVirtual: true,
        kind: RemoteDisplayKind.windowMatch,
      ),
    );
    _displaysController.add(currentDisplays);
    final replacingId = oldId ?? _matchSourceId;
    final selected = [
      for (final selectedId in _subscribed) selectedId == replacingId ? id : selectedId,
    ];
    if (!_matchWindowMultiDisplay) {
      _setSubscriptions([id]);
    } else {
      if (oldId == null && !selected.contains(id)) {
        if (selected.length == 4) selected.removeAt(0);
        selected.insert(0, id);
      }
      _setSubscriptions(selected);
    }
    _displayFrames[id]?.render();
    if (_frames.hasListener || _latest != null) _renderFrame();
    _matchWindowEvents.add(matchWindowState);
    return matched;
  }

  @override
  Future<void> endMatchWindow() async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!_matchWindowSupported) _failMatchWindow('virtual_display_unsupported');
    if (_matchedDisplay == null) _failMatchWindow('virtual_display_not_found');
    simulateMatchWindowEnd();
  }

  /// Simulates the host ending the match from its local panel.
  void simulateMatchWindowEnd({String? failureCode}) => _endMatchWindow(failureCode: failureCode);

  /// Simulates another participant taking over this session's match.
  void simulateMatchWindowTakenOver(int participantId) => _endMatchWindow(
    failureCode: 'virtual_display_taken_over',
    takenOverBy: participantId,
  );

  /// Changes or clears the match owned by another participant in the mock roster.
  void simulateMatchWindowOccupancy(int? participantId) {
    if (_closed || _matchedDisplay != null || _matchWindowOccupant == participantId) return;
    _setMatchWindowOccupant(participantId);
    _displaysController.add(currentDisplays);
    _matchWindowEvents.add(matchWindowState);
  }

  void _setMatchWindowOccupant(int? participantId, {MatchedDisplay? geometry}) {
    final oldId = _sharedMatchDisplayId;
    _matchWindowOccupant = participantId;
    _sharedMatchDisplayId = null;
    if (oldId != null) {
      _displayList.removeWhere((display) => display.id == oldId);
      final retained = _subscribed.where((id) => id != oldId).toList();
      if (retained.isEmpty && _subscribed.isNotEmpty) retained.add(_displayList.first.id);
      _setSubscriptions(retained);
    }
    if (participantId != null) {
      final id = _nextVirtualDisplayId++;
      _sharedMatchDisplayId = id;
      _displayList.add(
        RemoteDisplay(
          id: id,
          name: 'Window Match',
          width: geometry?.width ?? 1280,
          height: geometry?.height ?? 720,
          scale: geometry?.hiDpi == true ? 2 : 1,
          isVirtual: true,
          kind: RemoteDisplayKind.windowMatch,
        ),
      );
    }
  }

  void _endMatchWindow({String? failureCode, int? takenOverBy}) {
    final matched = _matchedDisplay;
    if (matched == null) return;
    _matchedDisplay = null;
    _matchedMode = null;
    _matchWindowFailure = failureCode;
    _displayList.removeWhere((display) => display.id == matched.id);
    if (_primaryBeforeMatch case final primary?) {
      final index = _displayList.indexWhere(
        (display) => display.id == primary.id,
      );
      if (index >= 0) _displayList[index] = primary;
    }
    _primaryBeforeMatch = null;
    final retained = (_subscriptionsBeforeMatch ?? _subscribed)
        .where((id) => _displayList.any((display) => display.id == id))
        .toList();
    _subscriptionsBeforeMatch = null;
    if (!_matchWindowMultiDisplay && retained.isEmpty && _subscribed.isNotEmpty) {
      final source = _displayList.where((display) => display.id == _matchSourceId).firstOrNull;
      retained.add(source?.id ?? _displayList.first.id);
    }
    _matchSourceId = null;
    if (takenOverBy != null) {
      _matchWindowTakenOverBy = takenOverBy;
      _setMatchWindowOccupant(takenOverBy, geometry: matched);
    }
    _displaysController.add(currentDisplays);
    _setSubscriptions(retained);
    _matchWindowEvents.add(matchWindowState);
  }

  // One application on a screen of its own --------------------------------------

  final _appViewEvents = StreamController<AppViewState>.broadcast();
  final _appViews = <int, _MockAppView>{};
  int _nextAppViewId = 1;

  _MockAppView? get _activeAppView =>
      _appViews.values.where((view) => view.display != null).firstOrNull;
  AppViewDisplay? get _appViewDisplay => _activeAppView?.display;
  _MockAppView? _appViewFor(int? id) => id == null ? _activeAppView : _appViews[id];
  String? _appViewFailure;
  int? _appViewOccupant;
  int? _appViewTakenOverBy;
  AppViewEndReason? _appViewEndReason;
  AppViewNotice? _appViewNotice;
  int _appViewNoticeSeq = 0;
  int? _appViewFocus;

  /// The display the viewer last said it is at (`null` where no window of the
  /// session is in front); what a host would send its keys by.
  int? get appViewFocusedDisplay => _appViewFocus;

  /// A phone needs a host that lets it choose among the windows.
  bool get _appViewSupported =>
      peerPlatform == DevicePlatform.macos &&
      options.appView.supported &&
      (_desktopViewer || options.appView.windowChoices != null);
  bool get _appViewWindowsSupported =>
      _appViewSupported && supportsMultipleDisplays && options.appView.windowsSupported;
  bool get _appViewChoiceSupported => _appViewSupported && options.appView.windowChoices != null;
  bool get _appViewMultiSupported =>
      _appViewSupported && supportsMultipleDisplays && options.appView.multiSupported;

  List<WorkspaceApp> get _appViewApps =>
      options.appView.apps ??
      const [
        WorkspaceApp(
          id: 1,
          name: 'Safari',
          running: true,
          launchable: true,
          identifier: 'com.apple.Safari',
        ),
        WorkspaceApp(
          id: 2,
          name: 'Google Chrome',
          running: true,
          launchable: true,
          identifier: 'com.google.Chrome',
        ),
        WorkspaceApp(
          id: 3,
          name: 'Notes',
          running: false,
          launchable: true,
          identifier: 'com.apple.Notes',
        ),
        WorkspaceApp(
          id: 4,
          name: 'Terminal',
          running: false,
          launchable: true,
          identifier: 'com.apple.Terminal',
        ),
      ];

  String? get _appViewUnavailable {
    if (!_appViewSupported) return 'app_view_unsupported';
    if (!grantedPermissions.contains(SessionPermission.view)) return 'app_view_view_denied';
    if (!grantedPermissions.contains(SessionPermission.input)) return 'app_view_input_denied';
    if (!options.remoteVirtualDisplays) return 'app_view_disabled';
    return switch (options.appView.failureCode) {
      final code?
          when {
            'app_view_screen_recording_denied',
            'app_view_accessibility_denied',
            'app_view_occupied',
          }.contains(code) =>
        code,
      _ => _appViewOccupant == null ? null : 'app_view_occupied',
    };
  }

  AppViewKeyMapping? _appViewKeyMapping(_MockAppView? view) => view?.display == null
      ? null
      : AppViewKeyMapping(
          applies: options.appView.keyMappingApplies,
          enabled: view?.keyMapping ?? options.appView.keyMappingDefault,
          defaultEnabled: options.appView.keyMappingDefault,
        );

  @override
  AppViewState get appViewState {
    final unavailable = _appViewUnavailable;
    return AppViewState(
      supported: _appViewSupported && !_closed,
      windowsSupported: _appViewWindowsSupported && !_closed,
      windowChoiceSupported: _appViewChoiceSupported && !_closed,
      quitApplicationSupported:
          (_appViewWindowsSupported || _appViewChoiceSupported) &&
          options.appView.quitApplicationSupported &&
          !_closed,
      multiSupported: _appViewMultiSupported && !_closed,
      views: _appViewMultiSupported
          ? Map.unmodifiable({
              for (final entry in _appViews.entries)
                entry.key: AppViewInstanceState(
                  display: entry.value.display,
                  endReason: entry.value.endReason,
                  keyMapping: _appViewKeyMapping(entry.value),
                ),
            })
          : const {},
      available: !_closed && unavailable == null,
      display: _appViewDisplay,
      unavailableCode: unavailable,
      failureCode: _appViewFailure,
      occupantParticipantId: unavailable == 'app_view_occupied' ? _appViewOccupant : null,
      takenOverByParticipantId: _appViewTakenOverBy,
      endReason: _appViewEndReason,
      keyMapping: _appViewKeyMapping(_activeAppView),
      notice: _appViewNotice,
    );
  }

  @override
  Stream<AppViewState> get appViewChanges => _appViewEvents.stream;

  void _emitAppView() {
    if (!_appViewEvents.isClosed) _appViewEvents.add(appViewState);
  }

  Never _failAppView(String code) {
    _appViewFailure = code;
    _emitAppView();
    throw KdError(code, 'Application request failed');
  }

  @override
  Future<List<WorkspaceApp>> listAppViewApps() async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (_appViewUnavailable case final code? when code != 'app_view_occupied') {
      throw KdError(code, 'Applications are unavailable');
    }
    return _appViewApps;
  }

  late final _appViewChoices = {
    for (final MapEntry(:key, :value) in (options.appView.windowChoices ?? const {}).entries)
      key: [...value],
  };

  void _requireAppViewChoices() {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!_appViewChoiceSupported) {
      throw const KdError('app_view_unsupported', 'Window selection is unavailable');
    }
  }

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) async {
    _requireAppViewChoices();
    final windows = _appViewChoices[appId] ?? const [];
    return AppViewWindowCatalog(
      windows: [
        for (final (i, window) in windows.indexed)
          AppViewWindowChoice(
            windowId: window.windowId,
            title: window.title,
            frontmost: i == 0,
            thumbnailPng: window.thumbnailPng,
          ),
      ],
      canOpenNewWindow: true,
    );
  }

  /// Brings the chosen windows to the front, or adds one.
  void _selectAppViewWindows(int appId, AppViewWindowSelection selection) {
    final windows = _appViewChoices.putIfAbsent(appId, () => []);
    if (selection.newWindow) {
      final id = windows.fold(0, (id, window) => window.windowId > id ? window.windowId : id) + 1;
      windows.insert(0, AppViewWindowChoice(windowId: id, title: ''));
      return;
    }
    for (final id in selection.windowIds) {
      final at = windows.indexWhere((window) => window.windowId == id);
      if (at < 0) _failAppView('app_view_window_not_found');
      windows.insert(0, windows.removeAt(at));
    }
  }

  @override
  Future<AppViewDisplay> startAppViewSelected(
    int appId,
    MatchWindowSize size,
    AppViewWindowSelection selection, {
    bool seamless = false,
    bool takeOver = false,
  }) async {
    _requireAppViewChoices();
    final shown = _startAppView(appId, size, takeOver: takeOver, seamless: seamless);
    _selectAppViewWindows(appId, selection);
    return shown;
  }

  @override
  Future<void> openAppViewWindows(int appViewId, AppViewWindowSelection selection) async {
    _requireAppViewChoices();
    final view = _appViews[appViewId];
    if (view?.display == null) _failAppView('app_view_not_active');
    _selectAppViewWindows(view!.catalogId, selection);
    _emitAppView();
  }

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async => _startAppView(appId, size, seamless: seamless);

  @override
  Future<AppViewDisplay> takeOverAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    try {
      mockCollaboration.requireSharedAction();
    } on KdError catch (error) {
      _failAppView(error.code);
    }
    return _startAppView(appId, size, takeOver: true, seamless: seamless);
  }

  AppViewDisplay _startAppView(
    int appId,
    MatchWindowSize size, {
    bool takeOver = false,
    bool seamless = false,
  }) {
    final replacing = takeOver && _appViewOccupant != null;
    _checkAppView(size, replacing: replacing);
    final app = _appViewApps.where((app) => app.id == appId).firstOrNull;
    if (app == null) _failAppView('app_view_app_not_found');
    final open = _appViews.values.where((view) => view.display != null);
    if (!_appViewMultiSupported && open.isNotEmpty) _failAppView('app_view_window_busy');
    if (open.any((view) => view.catalogId == appId)) _failAppView('app_view_occupied');
    if (open.length == 4) _failAppView('app_view_limit_reached');
    if (replacing) _setAppViewOccupant(null);
    _appViewEndReason = null;
    _appViewTakenOverBy = null;
    _appViewNotice = null;
    final id = _appViewMultiSupported ? _nextAppViewId++ : 0;
    final view = _MockAppView(id, appId, size);
    _appViews[id] = view;
    final asWindows = seamless && _appViewWindowsSupported;
    final shown = _setAppViewDisplay(
      view,
      size,
      app.name,
      _nextVirtualDisplayId++,
      seamless: asWindows,
    );
    if (asWindows) scheduleMicrotask(() => _startWindows(shown, size));
    return shown;
  }

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) async {
    _checkAppView(size);
    final view = _appViewFor(appViewId);
    final current = view?.display;
    if (view == null || current == null) _failAppView('app_view_not_active');
    final mode = view.mode;
    final rebuild =
        mode.hiDpi != size.hiDpi || size.width > mode.maxWidth || size.height > mode.maxHeight;
    if (rebuild) view.mode = size;
    return _setAppViewDisplay(
      view,
      size,
      current.appName,
      rebuild ? _nextVirtualDisplayId++ : current.id,
      seamless: current.seamless,
    );
  }

  void _checkAppView(MatchWindowSize size, {bool replacing = false}) {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (_appViewUnavailable case final code? when !replacing || code != 'app_view_occupied') {
      _failAppView(code);
    }
    if (size.width < 320 ||
        size.height < 180 ||
        size.width.isOdd ||
        size.height.isOdd ||
        size.width > size.maxWidth ||
        size.height > size.maxHeight ||
        size.maxWidth > 16383 ||
        size.maxHeight > 16383 ||
        size.maxWidth * size.maxHeight > 33554432) {
      _failAppView('app_view_invalid_size');
    }
    if (options.appView.failureCode case final code?) _failAppView(code);
  }

  AppViewDisplay _setAppViewDisplay(
    _MockAppView view,
    MatchWindowSize size,
    String appName,
    int id, {
    bool seamless = false,
  }) {
    final oldId = view.display?.id;
    _displayList.removeWhere((display) => display.id == oldId);
    final shown = AppViewDisplay(
      id: id,
      appViewId: view.id,
      width: size.width,
      height: size.height,
      hiDpi: size.hiDpi,
      appName: appName,
      seamless: seamless,
    );
    view.display = shown;
    _appViewFailure = null;
    final right = _displayList.isEmpty ? null : _displayList.last;
    _displayList.add(
      RemoteDisplay(
        id: id,
        name: appName,
        width: size.width,
        height: size.height,
        scale: size.hiDpi ? 2 : 1,
        x: right == null ? 0 : right.x + right.width,
        isVirtual: true,
        kind: RemoteDisplayKind.appView,
      ),
    );
    _displaysController.add(currentDisplays);
    final selected = [for (final id0 in _subscribed) id0 == oldId ? id : id0];
    if (!supportsMultipleDisplays) {
      _setSubscriptions([id]);
    } else {
      if (oldId == null && (!_appViewMultiSupported || !seamless)) {
        final ordinary = selected
            .where(
              (id) =>
                  _displayList.any((d) => d.id == id && d.kind != RemoteDisplayKind.appViewWindow),
            )
            .length;
        if (ordinary == 4) {
          final displaced = selected.lastIndexWhere(
            (id) => _displayList.any(
              (d) =>
                  d.id == id &&
                  d.kind != RemoteDisplayKind.appViewWindow &&
                  d.kind != RemoteDisplayKind.appView,
            ),
          );
          if (displaced >= 0) selected.removeAt(displaced);
        }
        selected.add(id);
      }
      _setSubscriptions(selected);
    }
    _displayFrames[id]?.render();
    _emitAppView();
    return shown;
  }

  @override
  Future<void> endAppView({int? appViewId}) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (_appViewFor(appViewId)?.display == null) _failAppView('app_view_not_active');
    _endAppView(AppViewEndReason.requested, appViewId: appViewId);
  }

  /// Simulates the end of the application screen: the application quit
  /// ([AppViewEndReason.appExited]), the person at the host ended it
  /// ([AppViewEndReason.hostEnded]), and so on.
  void simulateAppViewEnd(AppViewEndReason reason, {int? takenOverBy, int? appViewId}) =>
      _endAppView(reason, takenOverBy: takenOverBy, appViewId: appViewId);

  /// Simulates another participant taking over this session's application
  /// screen.
  void simulateAppViewTakenOver(int participantId) =>
      _endAppView(AppViewEndReason.takenOver, takenOverBy: participantId);

  /// Changes or clears the application screen held by another participant.
  void simulateAppViewOccupancy(int? participantId) {
    if (_closed || _appViewDisplay != null || _appViewOccupant == participantId) return;
    _setAppViewOccupant(participantId);
    _emitAppView();
  }

  /// Simulates a reminder from the host: the next one has a greater `seq`.
  void simulateAppViewNotice(
    AppViewNoticeKind kind, {
    String? appName,
    String? owner,
    int? seq,
    int? appViewId,
  }) {
    final view = _appViewFor(appViewId);
    if (_closed || view?.display == null) return;
    _appViewNotice = AppViewNotice(
      appViewId: view!.id,
      kind: kind,
      seq: seq ?? ++_appViewNoticeSeq,
      appName: appName,
      owner: owner,
    );
    _emitAppView();
  }

  void _setAppViewOccupant(int? participantId) => _appViewOccupant = participantId;

  void _endAppView(AppViewEndReason reason, {int? takenOverBy, int? appViewId}) {
    final view = _appViewFor(appViewId);
    final shown = view?.display;
    if (view == null || shown == null) return;
    view.display = null;
    view.endReason = reason;
    if (_appViewNotice?.appViewId == view.id) _appViewNotice = null;
    _appViewEndReason = reason;
    _setAppBadge(null, view.id);
    final gone = _dropWindowStreams(view, const []);
    view.windows = null;
    _emitWindowLists();
    _displayList.removeWhere((display) => display.id == shown.id || gone.contains(display.id));
    final retained = _subscribed.where((id) => id != shown.id && !gone.contains(id)).toList();
    if (retained.isEmpty && _subscribed.isNotEmpty) retained.add(_displayList.first.id);
    if (takenOverBy != null) {
      _appViewTakenOverBy = takenOverBy;
      _appViewOccupant = takenOverBy;
    }
    _displaysController.add(currentDisplays);
    _setSubscriptions(retained);
    _emitAppView();
  }

  @override
  Future<void> focusAppViewDisplay(int? displayId) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!options.appView.focusSupported) {
      throw const KdError('invalid_argument', 'Unknown request');
    }
    _appViewFocus = displayId;
  }

  @override
  Future<AppViewKeyMapping?> setAppViewKeyMapping(bool enabled, {int? appViewId}) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!options.appView.focusSupported) {
      throw const KdError('invalid_argument', 'Unknown request');
    }
    final view = _appViewFor(appViewId);
    if (view == null || view.display == null) {
      throw const KdError('app_view_not_active', 'No application');
    }
    view.keyMapping = enabled;
    _emitAppView();
    return _appViewKeyMapping(view);
  }

  // The windows of the application, each as a stream of its own -----------------

  AppViewWindows? get _appWindows => appViewWindowLists.values.firstOrNull;
  final _appWindowListEvents = StreamController<Map<int, AppViewWindows>>.broadcast();
  final _appWindowEvents = StreamController<AppViewWindows?>.broadcast();

  /// What the viewer asked of the windows, oldest first: for tests.
  final List<String> appViewWindowLog = [];

  /// Where the viewer put its input: stream, position and what it was. For tests.
  final List<(int, int, int, AppViewPointerEvent)> appViewPointerLog = [];

  MockAppWindowStyle get _windowStyle => MockAppWindowStyle(
    fontFamily: options.appView.windowFontFamily,
    chinese: options.appView.chinese,
    cornerRadiusPoints: options.appView.windowCornerRadiusPoints,
    dark: options.appView.windowsDark,
  );

  @override
  AppViewWindows? get appViewWindows => _appWindows;
  @override
  Stream<AppViewWindows?> get appViewWindowChanges => _appWindowEvents.stream;
  @override
  Map<int, AppViewWindows> get appViewWindowLists => Map.unmodifiable({
    for (final entry in _appViews.entries) entry.key: ?entry.value.windows,
  });
  @override
  Stream<Map<int, AppViewWindows>> get appViewWindowListChanges => _appWindowListEvents.stream;

  void _startWindows(AppViewDisplay stage, MatchWindowSize size) {
    if (_closed || _appViews[stage.appViewId]?.display == null) return;
    simulateAppViewWindows(
      options.appView.initialWindows ??
          [
            AppViewWindow(
              windowId: 1,
              kind: AppViewWindowKind.normal,
              title: stage.appName,
              widthPx: math.min(size.width, 1200),
              heightPx: math.min(size.height, 800),
              widthPoints: math.min(size.width, 1200) / 2,
              heightPoints: math.min(size.height, 800) / 2,
              xPoints: 40,
              yPoints: 24,
              active: true,
              streamId: 0,
            ),
          ],
      appViewId: stage.appViewId,
    );
  }

  void _emitWindowLists() {
    if (!_appWindowListEvents.isClosed) _appWindowListEvents.add(appViewWindowLists);
    if (!_appWindowEvents.isClosed) _appWindowEvents.add(_appWindows);
  }

  /// Makes the list of windows the host reports [windows], as the host would after
  /// a window came, went or changed. A window of its own that names no stream
  /// (`streamId` null) is one the host has paused; one whose `streamId` is 0 is given
  /// a stream here. The pictures of the streams are drawn from the list.
  void simulateAppViewWindows(List<AppViewWindow> windows, {int? appViewId}) {
    final view = _appViewFor(appViewId);
    final stage = view?.display;
    if (_closed || view == null || stage == null) return;
    final solved = [
      for (final w in windows)
        if (w.parentWindowId == null && w.streamId == 0)
          _withStream(w, view.streamOfWindow.putIfAbsent(w.windowId, () => _nextVirtualDisplayId++))
        else
          w,
    ];
    // A menu is on the stream of its window, and the picture shows both.
    final streamOf = {
      for (final w in solved)
        if (w.parentWindowId == null) w.windowId: w.streamId,
    };
    final settled = [
      for (final w in solved)
        if (w.parentWindowId != null)
          _withStream(w, streamOf[w.parentWindowId])
        else
          _withCapture(w, solved),
    ];
    final streams = [
      for (final w in settled)
        if (w.parentWindowId == null && w.streamId != null) w.streamId!,
    ];
    final gone = _dropWindowStreams(view, streams);
    for (final w in settled) {
      if (w.parentWindowId != null || w.streamId == null) continue;
      final index = _displayList.indexWhere((d) => d.id == w.streamId);
      final capture = w.captureRect;
      final display = RemoteDisplay(
        id: w.streamId!,
        name: w.title,
        width: capture.width.round(),
        height: capture.height.round(),
        isVirtual: true,
        kind: RemoteDisplayKind.appViewWindow,
      );
      if (index < 0) {
        _displayList.add(display);
      } else {
        _displayList[index] = display;
      }
    }
    _displaysController.add(currentDisplays);
    final subscribed = [
      ..._subscribed.where((id) => !gone.contains(id) && !streams.contains(id)),
      for (final window in settled)
        if (window.parentWindowId == null &&
            window.streamId != null &&
            !view.excludedWindows.contains(window.windowId))
          window.streamId!,
    ];
    _setSubscriptions(subscribed);
    for (final id in streams) {
      _displayFrames[id]?.render();
    }
    view.windows = AppViewWindows(
      appViewId: view.id,
      displayId: stage.id,
      windows: settled,
      subscribedDisplayIds: subscribed,
      iconPng: view.windows?.iconPng,
    );
    _emitWindowLists();
  }

  static AppViewWindow _withStream(AppViewWindow w, int? stream) =>
      w.copyWith(streamId: () => stream);

  /// The window with the rectangle of its picture: its content and every menu
  /// that belongs to it, when the list did not say.
  static AppViewWindow _withCapture(AppViewWindow w, List<AppViewWindow> all) {
    if (w.captureWidthPx > 0 && w.captureHeightPx > 0) return w;
    var rect = w.contentRect;
    for (final child in all) {
      if (child.parentWindowId == w.windowId) rect = rect.expandToInclude(w.contentRectOf(child));
    }
    return w.copyWith(
      captureXPx: rect.left.floor(),
      captureYPx: rect.top.floor(),
      captureWidthPx: rect.width.ceil(),
      captureHeightPx: rect.height.ceil(),
    );
  }

  Set<int> _dropWindowStreams(_MockAppView view, List<int> keep) {
    final gone =
        view.windows?.windows
            .map((window) => window.streamId)
            .whereType<int>()
            .where((id) => !keep.contains(id))
            .toSet() ??
        {};
    _displayList.removeWhere((d) => gone.contains(d.id));
    for (final id in gone) {
      _displayFrames.remove(id)?.close();
    }
    return gone;
  }

  // What the application tells: its notifications and the number on its icon ----

  final _appNotifications = StreamController<AppViewNotification>.broadcast();
  final _appBadgeEvents = StreamController<String?>.broadcast();
  final _appBadgeValues = <int, String>{};
  final _appBadgesEvents = StreamController<Map<int, String>>.broadcast();
  int _appNotificationSeq = 0;

  @override
  Stream<AppViewNotification> get appViewNotifications => _appNotifications.stream;
  @override
  String? get appViewBadge => _appBadgeValues.values.firstOrNull;
  @override
  Stream<String?> get appViewBadgeChanges => _appBadgeEvents.stream;
  @override
  Map<int, String> get appViewBadges => Map.unmodifiable(_appBadgeValues);
  @override
  Stream<Map<int, String>> get appViewBadgesChanges => _appBadgesEvents.stream;

  /// Simulates a notification the application showed on the host. The next one has
  /// a greater sequence number, as the host counts them; [sequence] says another.
  /// Nothing happens while no application is up.
  void simulateAppViewNotification({
    String? appName,
    String title = '',
    String body = '',
    int? sequence,
    DateTime? at,
    int? appViewId,
  }) {
    final shown = _appViewFor(appViewId)?.display;
    if (_closed || shown == null || _appNotifications.isClosed) return;
    _appNotifications.add(
      AppViewNotification(
        appViewId: shown.appViewId,
        appName: appName ?? shown.appName,
        title: title,
        body: body,
        timestampMs: (at ?? DateTime.now()).millisecondsSinceEpoch,
        sequence: sequence ?? ++_appNotificationSeq,
      ),
    );
  }

  /// Simulates the host changing the number on the application's icon; null or an
  /// empty text clears it. Nothing happens while no application is up.
  void simulateAppViewBadge(String? text, {int? appViewId}) {
    final view = _appViewFor(appViewId);
    if (_closed || view?.display == null) return;
    _setAppBadge(text, view!.id);
  }

  void _setAppBadge(String? text, int id) {
    final next = text == null || text.trim().isEmpty ? null : text.trim();
    if (_appBadgeValues[id] == next) return;
    final before = appViewBadge;
    if (next == null) {
      _appBadgeValues.remove(id);
    } else {
      _appBadgeValues[id] = next;
    }
    if (!_appBadgesEvents.isClosed) _appBadgesEvents.add(appViewBadges);
    if (before != appViewBadge && !_appBadgeEvents.isClosed) _appBadgeEvents.add(appViewBadge);
  }

  @override
  Future<AppViewWindow?> operateAppViewWindow(
    int windowId,
    AppViewWindowAction action, {
    int? widthPx,
    int? heightPx,
    int? appViewId,
  }) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    final view = _appViewFor(appViewId);
    final snapshot = view?.windows;
    final quit = action == AppViewWindowAction.quitApplication;
    if (quit ? view?.display == null : snapshot == null) {
      throw const KdError('app_view_not_active', 'No application');
    }
    appViewWindowLog.add(
      '${action.name} $windowId${widthPx == null ? '' : ' ${widthPx}x$heightPx'}',
    );
    if (options.appView.failureCode case final code?) {
      throw KdError(code, 'Window request failed');
    }
    if (quit) {
      if (!appViewState.quitApplicationSupported) {
        throw const KdError('app_view_unsupported', 'Quit is unavailable');
      }
      _endAppView(AppViewEndReason.appExited, appViewId: appViewId);
      return null;
    }
    final window = snapshot?.byId(windowId);
    if (snapshot == null || window == null) {
      throw const KdError('app_view_window_not_found', 'No such window');
    }
    switch (action) {
      case AppViewWindowAction.close:
        simulateAppViewWindows([
          for (final w in snapshot.windows)
            if (w.windowId != windowId && w.parentWindowId != windowId) _resetCapture(w),
        ], appViewId: appViewId);
        return null;
      case AppViewWindowAction.activate:
        simulateAppViewWindows([
          for (final w in snapshot.windows)
            if (w.parentWindowId == null)
              _resetCapture(w.copyWith(active: w.windowId == windowId))
            else
              _resetCapture(w),
        ], appViewId: appViewId);
      case AppViewWindowAction.resize || AppViewWindowAction.zoom:
        final scale = window.pixelsPerPoint;
        final wide = math.max(160, widthPx ?? window.widthPx);
        final high = math.max(120, heightPx ?? window.heightPx);
        simulateAppViewWindows([
          for (final w in snapshot.windows)
            if (w.windowId == windowId)
              _resetCapture(
                w.copyWith(
                  widthPx: wide,
                  heightPx: high,
                  widthPoints: wide / scale,
                  heightPoints: high / scale,
                ),
              )
            else
              _resetCapture(w),
        ], appViewId: appViewId);
      case AppViewWindowAction.minimize || AppViewWindowAction.quitApplication:
        break;
    }
    return _appViewFor(appViewId)?.windows?.byId(windowId);
  }

  /// The window with its capture rectangle recomputed on the next list.
  static AppViewWindow _resetCapture(AppViewWindow w) => w.parentWindowId != null
      ? w
      : w.copyWith(captureXPx: 0, captureYPx: 0, captureWidthPx: 0, captureHeightPx: 0);

  @override
  Future<void> reportAppViewWindowVisibility(
    int windowId,
    int streamId,
    bool visible, {
    AppViewWindowPresence? presence,
  }) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
  }

  @override
  Future<void> setAppViewWindowsSubscribed(
    List<int> windowIds, {
    int? appViewId,
    required bool subscribed,
  }) async {
    final view = _appViewFor(appViewId);
    final snapshot = view?.windows;
    if (view == null || snapshot == null) return;
    if (subscribed) {
      view.excludedWindows.removeAll(windowIds);
    } else {
      view.excludedWindows.addAll(windowIds);
    }
    simulateAppViewWindows(snapshot.windows, appViewId: appViewId);
  }

  @override
  Future<void> refreshAppViewWindow(int streamId) async {
    _displayFrames[streamId]?.render();
  }

  @override
  Future<bool> probeAppViewDrag(int streamId, int x, int y, {int? windowId}) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    final band = options.appView.nativeTitleBarPx;
    return _acceptsInput && band > 0 && y >= 0 && y < band;
  }

  @override
  Future<void> sendAppViewPointer(int streamId, int x, int y, AppViewPointerEvent event) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (!_acceptsInput) return;
    appViewPointerLog.add((streamId, x, y, event));
  }

  @override
  Stream<List<RemoteDisplay>> get displays => _displaysController.stream;
  @override
  List<RemoteDisplay> get currentDisplays => List.unmodifiable(_displayList);
  @override
  int? get activeDisplayId => _subscribed.firstOrNull;
  @override
  Stream<int?> get activeDisplayChanges => _activeDisplayController.stream;

  RemoteDisplay get _display => _displayList[_activeIndex];

  @override
  Future<void> selectDisplay(int displayId) async {
    await subscribeDisplays([displayId]);
    _terminal('display ${_display.id}: ${_display.width} x ${_display.height}');
  }

  void _resetMouse() {
    _scene.mouse = ui.Offset(_display.width / 2, _display.height / 2);
    _cursorPos = _scene.mouse;
  }

  // Frames -----------------------------------------------------------------

  late final StreamController<ui.Image> _frames = StreamController.broadcast(
    onListen: _onFramesListen,
    onCancel: _onFramesCancel,
  );
  final DesktopScene _scene;
  late final DesktopPainter _painter = DesktopPainter(
    deviceName: options.demoData == null ? null : peerName,
    fontFamily: options.demoData?.fontFamily,
    demo: switch (options.demoData) {
      final demo? => DemoDesktop(
        chinese: demo.chinese,
        platform: peerPlatform,
        fontFamily: demo.fontFamily,
      ),
      null => null,
    },
  );
  final Stopwatch _clock = Stopwatch();
  late final _startedAt = options.now();
  Duration get _elapsed =>
      options.demoData == null ? _clock.elapsed : options.now().difference(_startedAt);
  Timer? _frameTimer;
  ui.Image? _latest;
  ui.Image? _previous;

  @override
  int? get textureId => null;
  @override
  Stream<ui.Image>? get frames => _frames.stream;

  /// Whether the app put this session off screen; no frames come meanwhile.
  bool background = false;

  @override
  Future<void> setBackground(bool background) async {
    if (_closed) throw const KdError('closed', 'The remote session has closed');
    if (background) _releaseKeys();
    this.background = background;
    if (!background && _frames.hasListener) _renderFrame();
  }

  @override
  ui.Image? get latestFrame {
    if (_latest == null && !_closed) _renderFrame();
    return _latest;
  }

  void _onFramesListen() {
    if (_closed) return;
    if (options.animate) {
      _frameTimer ??= Timer.periodic(
        Duration(microseconds: 1000000 ~/ math.max(1, options.frameRate)),
        (_) {
          if (!background) _renderFrame();
        },
      );
    }
    scheduleMicrotask(() {
      if (!background) _renderFrame();
    });
  }

  void _onFramesCancel() {
    _frameTimer?.cancel();
    _frameTimer = null;
  }

  /// Renders and publishes one frame right now (for tests and previews).
  void debugRenderFrame() {
    _renderFrame();
    for (final source in _displayFrames.values.toList()) {
      source.render();
    }
  }

  void _renderFrame() {
    if (_closed || !_windowsDesktopReady) return;
    final target = _workspace?.currentTarget;
    if (_subscribed.isEmpty && target == null) return;
    final image = target == null
        ? _renderDesktop()
        : _workspace!.renderTarget(target, rasterScale: _rasterScale);
    _previous?.dispose();
    _previous = _latest;
    _latest = image;
    _frameTimes.add(_elapsed.inMilliseconds);
    if (_frames.hasListener) _frames.add(image);
  }

  ui.Image _renderDesktop() => _renderScene(_display, _scene, _activeIndex);

  int get _rasterScale => options.demoData?.rasterScale ?? 1;

  void _paintDemoWindow(ui.Canvas canvas, ui.Size size, int appId) {
    _scene
      ..now = options.now()
      ..t = _elapsed.inMilliseconds / 1000.0;
    _painter.demo!.paintWindow(
      canvas,
      size,
      switch (appId) {
        1 => 1,
        5 => 2,
        6 => 3,
        _ => 4,
      },
      _scene,
    );
  }

  ui.Image _renderScene(RemoteDisplay display, DesktopScene scene, int index) {
    if (display.kind == RemoteDisplayKind.appViewWindow) {
      final snapshot = appViewWindowLists.values
          .where((list) => list.windows.any((w) => w.streamId == display.id))
          .firstOrNull;
      final top = snapshot?.topLevel.where((w) => w.streamId == display.id).firstOrNull;
      if (snapshot != null && top != null) {
        return paintMockAppWindow(top, snapshot.childrenOf(top.windowId), _windowStyle);
      }
    }
    scene
      ..size = ui.Size(display.width.toDouble(), display.height.toDouble())
      ..matched = display.name == 'Window Match' || display.kind == RemoteDisplayKind.appView
      ..displayIndex = index
      ..now = options.now()
      ..t = _elapsed.inMilliseconds / 1000.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final scale = _rasterScale;
    if (scale != 1) canvas.scale(scale.toDouble());
    _painter.paint(canvas, scene);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(display.width * scale, display.height * scale);
    picture.dispose();
    return image;
  }

  // Cursor -----------------------------------------------------------------

  final StreamController<RemoteCursor> _cursorController = StreamController.broadcast();
  ui.Image? _arrow;
  ui.Image? _iBeam;
  ui.Offset _cursorPos = ui.Offset.zero;
  RemoteCursor? _cursor;
  bool _cursorShapeUnknown = false;
  Timer? _remoteCursorTimer;

  static const _arrowHotspot = ui.Offset(1, 1);
  static const _iBeamHotspot = ui.Offset(8, 14);

  @override
  Stream<RemoteCursor> get cursor => _cursorController.stream;

  @override
  RemoteCursor get currentCursor => _cursor ??= _buildCursor();

  @override
  bool get cursorFollow => options.cursorFollow;

  /// Pretends the other side never described its cursor (shape stays null),
  /// as a host that cannot read cursor images does.
  void simulateUnknownCursorShape(bool unknown) {
    _cursorShapeUnknown = unknown;
    _emitCursor(shapeOnly: true);
  }

  /// Moves the host cursor independently of this controller's input.
  void simulateRemoteCursorMove(ui.Offset position) {
    if (_closed) return;
    final next = _clampCursor(position.dx, position.dy);
    if (next == _cursorPos) return;
    _scene.mouse = _cursorPos = next;
    _emitCursor(movedExternally: cursorFollow);
  }

  /// Starts or stops periodic host-side movement in the current display.
  void setRemoteCursorMotion(bool enabled) {
    if (enabled && !_closed) {
      _remoteCursorTimer ??= Timer.periodic(const Duration(seconds: 2), (
        timer,
      ) {
        if (_currentState.kind != SessionStateKind.connected) return;
        final step = timer.tick.isOdd ? 0.25 : 0.75;
        simulateRemoteCursorMove(
          ui.Offset(_display.width * step, _display.height * step),
        );
      });
    } else {
      _remoteCursorTimer?.cancel();
      _remoteCursorTimer = null;
    }
  }

  RemoteCursor _buildCursor({
    ui.Offset? reportedPosition,
    bool movedExternally = false,
  }) {
    final position = reportedPosition ?? _cursorPos;
    if (_cursorShapeUnknown) {
      return RemoteCursor(
        position: position,
        displayId: _display.id,
        movedExternally: movedExternally,
      );
    }
    final displaySize = ui.Size(_display.width.toDouble(), _display.height.toDouble());
    final text = options.demoData == null
        ? DesktopLayout(displaySize).isTextArea(_cursorPos)
        : _display.name != 'Window Match' &&
              DemoLayout(displaySize, peerPlatform, _activeIndex).isTextArea(_cursorPos);
    return RemoteCursor(
      shape: text ? (_iBeam ??= MockCursorShapes.iBeam()) : (_arrow ??= MockCursorShapes.arrow()),
      hotspot: text ? _iBeamHotspot : _arrowHotspot,
      position: position,
      displayId: _display.id,
      movedExternally: movedExternally,
    );
  }

  void _emitCursor({bool shapeOnly = false, bool movedExternally = false}) {
    final next = _buildCursor(
      reportedPosition: shapeOnly ? _cursor?.position : null,
      movedExternally: movedExternally,
    );
    if (shapeOnly && _cursor != null && identical(_cursor!.shape, next.shape)) {
      return;
    }
    _cursor = next;
    if (!_cursorController.isClosed) _cursorController.add(next);
  }

  // Health -----------------------------------------------------------------

  final StreamController<LinkStatus> _linkController = StreamController.broadcast();
  final StreamController<HostInputStatus> _hostInputController = StreamController.broadcast();
  LinkStatus _link = LinkStatus.good;
  HostInputStatus _hostInput = const HostInputStatus.ok();

  @override
  LinkStatus get linkStatus => _link;
  @override
  Stream<LinkStatus> get linkStatusChanges => _linkController.stream;
  @override
  HostInputStatus get hostInputStatus => _hostInput;
  @override
  Stream<HostInputStatus> get hostInputStatusChanges => _hostInputController.stream;
  @override
  bool? get macosScreenLocked => null;
  @override
  Stream<bool?> get macosScreenLockedChanges => const Stream.empty();

  /// Sets the link health the interface sees.
  void simulateLinkStatus(LinkStatus status) {
    if (_closed || _link == status) return;
    _link = status;
    _linkController.add(status);
  }

  /// Nothing has arrived from the other side for a while.
  void simulateLinkStalled({DateTime? since}) => simulateLinkStatus(
    LinkStatus(LinkHealth.stalled, since: since ?? DateTime.now()),
  );

  /// The transport lost the path and is on reconnect attempt [attempt].
  void simulateLinkReconnecting({int attempt = 1, DateTime? since}) => simulateLinkStatus(
    LinkStatus(
      LinkHealth.reconnecting,
      since: since ?? DateTime.now(),
      attempt: attempt,
    ),
  );

  /// The link works again.
  void simulateLinkRecovered() => simulateLinkStatus(LinkStatus.good);

  /// The session is lost and the core opens it again by itself, until
  /// [simulateReopened] or [mockEndSession].
  void simulateReopening() => _setState(const SessionState(SessionStateKind.authenticating));

  /// It is a new session with the other computer, which has put its windows back. By now
  /// [appViewOccupant] has the screen for applications.
  void simulateReopened({int? appViewOccupant}) {
    _setAppViewOccupant(appViewOccupant);
    _appViewEvents.add(const AppViewState());
    _appViews.keys.toList().forEach(
      (id) => _endAppView(AppViewEndReason.disconnected, appViewId: id),
    );
    if (_workspace case final old?) {
      _workspace = _newWorkspace();
      old.dispose();
    }
    _setState(const SessionState(SessionStateKind.connected));
  }

  /// The other computer reports that it cannot apply the input it was granted
  /// ([issue]), or that it can again (null).
  void simulateHostInputIssue(HostInputIssue? issue) {
    final next = issue == null ? const HostInputStatus.ok() : HostInputStatus.blocked(issue);
    if (_closed || _hostInput == next) return;
    _hostInput = next;
    _hostInputController.add(next);
  }

  // Settings of the session ------------------------------------------------

  QualityPreset _quality;
  bool _viewOnly;
  KeyboardMode _keyboardMode;
  bool _macShortcutMapping;
  InputMethodMode _inputMethodMode = InputMethodMode.local;
  final StreamController<bool> _viewOnlyController = StreamController.broadcast();

  @override
  QualityPreset get quality => _quality;

  late final ValueNotifier<GameModeStatus> _gameMode;

  @override
  ValueListenable<GameModeStatus> get gameModeState => _gameMode;

  @override
  int? get nativeInputHandle => null;

  @override
  Future<void> updateGameMode(bool enabled, int fps) async {
    final previous = _gameMode.value;
    if (_closed) throw const KdError('closed', 'The remote session has closed');
    if (!previous.supported) {
      throw const KdError('game_mode_unsupported', 'Game mode is unavailable');
    }
    final display = _display;
    final longSide = math.max(display.width, display.height);
    final shortSide = math.min(display.width, display.height);
    final bitrate = switch ((longSide, shortSide)) {
      (<= 1920, <= 1080) => 30000,
      (<= 2560, <= 1440) => 50000,
      _ => 80000,
    };
    _gameMode.value = GameModeStatus(
      supported: previous.supported,
      suggested: previous.suggested,
      enabled: enabled,
      targetFps: enabled ? fps : 0,
      maxBitrateKbps: enabled ? bitrate : 0,
      relativeMouseSupported: previous.relativeMouseSupported,
    );
    _setStats(_baseStats());
  }

  @override
  Future<void> setQuality(QualityPreset preset) async {
    _quality = preset;
    if (_gameMode.value.enabled) await updateGameMode(false, 60);
    _terminal('quality: ${preset.kind.name}');
    if (!_degraded) _setStats(_baseStats());
  }

  @override
  bool get viewOnly => _viewOnly;
  @override
  Stream<bool> get viewOnlyChanges => _viewOnlyController.stream;
  @override
  Future<void> setViewOnly(bool viewOnly) async {
    if (_viewOnly == viewOnly) return;
    if (viewOnly) {
      _keysDown.clear();
      _buttons.clear();
    }
    _viewOnly = viewOnly;
    _syncInputSource();
    _terminal(viewOnly ? 'view only: on' : 'view only: off');
    _viewOnlyController.add(viewOnly);
    if (viewOnly && cursorFollow) _emitCursor();
  }

  @override
  void simulatePermissions(Set<SessionPermission> permissions) {
    final hadInput = grantedPermissions.contains(SessionPermission.input);
    final couldAdd = canAddVirtualDisplay;
    // Capture the existing state before replacing the grants.
    final annotationWasAvailable = annotationState.available;
    super.simulatePermissions(permissions);
    mockGroupChat.simulatePermission(permissions.contains(SessionPermission.chat));
    final canSeeInk = mockSharedAnnotationSupported && permissions.contains(SessionPermission.view);
    if (mockSharedAnnotations.supported != canSeeInk) {
      mockSharedAnnotations.reset(supported: canSeeInk);
    }
    mockCollaboration.simulateInputPermission(permissions.contains(SessionPermission.input));
    _syncInputSource();
    if (couldAdd != canAddVirtualDisplay) _virtualAvailability.add(canAddVirtualDisplay);
    if (_virtualDisplayId case final id? when !permissions.contains(SessionPermission.input)) {
      _removeVirtualDisplay(id);
    }
    if (_matchWindowUnavailable case final code? when _matchedDisplay != null) {
      simulateMatchWindowEnd(failureCode: code);
    } else if (_matchWindowSupported) {
      _matchWindowEvents.add(matchWindowState);
    }
    if (annotationWasAvailable != permissions.contains(SessionPermission.annotation)) {
      updateMockAnnotationPermission(permissions.contains(SessionPermission.annotation));
    }
    if (cursorFollow && hadInput && !permissions.contains(SessionPermission.input)) {
      _emitCursor();
    }
  }

  @override
  KeyboardMode get keyboardMode => _keyboardMode;
  @override
  Future<void> setKeyboardMode(KeyboardMode mode) async {
    _keyboardMode = mode;
    _terminal('keyboard mode: ${mode.name}');
  }

  @override
  bool get macShortcutMapping => _macShortcutMapping;

  @override
  Future<void> setMacShortcutMapping(bool enabled) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (enabled == _macShortcutMapping) return;
    if (_acceptsInput) {
      _releaseKeys();
      _buttons.clear();
    }
    _macShortcutMapping = enabled;
  }

  @override
  InputMethodMode get inputMethodMode => _inputMethodMode;

  @override
  Future<void> setInputMethodMode(InputMethodMode mode) async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    _inputMethodMode = mode;
    _syncInputSource();
  }

  static const _inputSources = [
    RemoteInputSource(id: 'pinyin', localizedName: '简体拼音', asciiCapable: false),
    RemoteInputSource(id: 'abc', localizedName: 'ABC', asciiCapable: true),
  ];
  int _inputSourceIndex = 0;
  int? _originalSourceIndex;
  final _inputSourceChanges = StreamController<RemoteInputSource?>.broadcast();
  RemoteInputSource? _remoteInputSource;

  @override
  RemoteInputSource? get remoteInputSource => _remoteInputSource;

  @override
  Stream<RemoteInputSource?> get remoteInputSourceChanges => _inputSourceChanges.stream;

  @override
  Future<void> switchRemoteInputSource() async {
    if (_closed) throw const KdError('closed', 'The session has closed');
    if (peerPlatform != DevicePlatform.macos) return;
    if (!_acceptsInput) {
      throw const KdError('permission_denied', 'Input is unavailable');
    }
    if (_originalSourceIndex != null) return;
    _inputSourceIndex = (_inputSourceIndex + 1) % _inputSources.length;
    _syncInputSource();
  }

  void _syncInputSource() {
    if (peerPlatform != DevicePlatform.macos) return;
    final canReport = !_closed && grantedPermissions.contains(SessionPermission.input);
    if (canReport && !_viewOnly && _inputMethodMode == InputMethodMode.local) {
      _originalSourceIndex ??= _inputSourceIndex;
      if (!_inputSources[_inputSourceIndex].asciiCapable) _inputSourceIndex = 1;
    } else if (_originalSourceIndex case final original?) {
      _inputSourceIndex = original;
      _originalSourceIndex = null;
    }
    final next = canReport ? _inputSources[_inputSourceIndex] : null;
    if (next == _remoteInputSource) return;
    _remoteInputSource = next;
    _inputSourceChanges.add(next);
  }

  // Input ------------------------------------------------------------------

  final List<String> _inputLog = [];
  final Set<int> _keysDown = {};
  final Set<int> _releasedKeys = {};
  final Set<MouseButton> _buttons = {};

  /// What the fake remote machine received, newest last. Entries look like
  /// `move 10.0,20.0`, `button left down`, `wheel 0.0,-120.0 px`,
  /// `key 0x70004 down 'a'`, `text hello`, `ctrl-alt-del`, `release-all`.
  /// Input ignored because of view-only mode is not recorded.
  List<String> get debugInputLog => List.unmodifiable(_inputLog);

  /// Pixel position of the remote mouse pointer.
  ui.Offset get debugMousePosition => _scene.mouse;

  /// Text typed so far into the fake prompt.
  String get debugTypedText => _scene.typed;

  /// HID usages currently held down.
  Set<int> get debugKeysDown => Set.unmodifiable(_keysDown);

  bool get _acceptsInput =>
      grantedPermissions.contains(SessionPermission.input) &&
      !_closed &&
      !_viewOnly &&
      _windowsDesktopReady &&
      _currentState.kind == SessionStateKind.connected;

  void _log(String entry) {
    _inputLog.add(entry);
    if (_inputLog.length > 500) _inputLog.removeAt(0);
  }

  void _terminal(String line) {
    _scene.terminalLines.add(line);
    if (_scene.terminalLines.length > 200) _scene.terminalLines.removeAt(0);
  }

  @override
  void sendMouseMove(double x, double y) {
    if (!_acceptsInput) return;
    if (cursorFollow) _cursor ??= _buildCursor();
    final p = _clampCursor(x, y);
    _log('move ${p.dx.toStringAsFixed(1)},${p.dy.toStringAsFixed(1)}');
    _scene.mouse = p;
    _cursorPos = p;
    _scene.lastEvent = 'move';
    _emitCursor(shapeOnly: cursorFollow);
  }

  @override
  final bool supportsPen;

  @override
  void sendPen(PenSample sample) {
    if (!supportsPen || !_acceptsInput) return;
    final point = sample.position;
    _log(
      'pen ${sample.phase.name} ${point.dx},${point.dy} '
      '${sample.pressure},${sample.tiltX},${sample.tiltY}',
    );
  }

  @override
  void sendMouseMoveToDisplay(int displayId, double x, double y) {
    if (!_acceptsInput || !_subscribed.contains(displayId)) return;
    if (displayId == activeDisplayId) {
      sendMouseMove(x, y);
      if (_displayFrames[displayId] case final frames?) frames.scene.mouse = _cursorPos;
      return;
    }
    final display = _displayList.firstWhere((display) => display.id == displayId);
    final position = ui.Offset(
      x.clamp(0, display.width - 1).toDouble(),
      y.clamp(0, display.height - 1).toDouble(),
    );
    if (_source(displayId) case final frames?) frames.scene.mouse = position;
    _log('move ${position.dx.toStringAsFixed(1)},${position.dy.toStringAsFixed(1)}');
    _cursor = RemoteCursor(position: position, displayId: displayId);
    _cursorController.add(_cursor!);
  }

  ui.Offset _clampCursor(double x, double y) => ui.Offset(
    x.clamp(0, _display.width - 1).toDouble(),
    y.clamp(0, _display.height - 1).toDouble(),
  );

  @override
  void sendMouseButton(MouseButton button, bool down) {
    if (!_acceptsInput) return;
    _log('button ${button.name} ${down ? 'down' : 'up'}');
    if (down) {
      _buttons.add(button);
    } else {
      _buttons.remove(button);
    }
    _scene.buttons
      ..clear()
      ..addAll(_buttons.map((b) => b.name));
    _scene.lastEvent = '${button.name} ${down ? 'down' : 'up'}';
    if (down && options.demoData != null) _demoPress(_scene.mouse);
  }

  /// A press on the fictional desktop moves the focus and selects a file.
  void _demoPress(ui.Offset position) {
    if (_display.name == 'Window Match' || _activeIndex != 0) return;
    final layout = DemoLayout(
      ui.Size(_display.width.toDouble(), _display.height.toDouble()),
      peerPlatform,
      _activeIndex,
    );
    final state = _scene.demo;
    final focus = layout.filesSearch.contains(position)
        ? DemoFocus.search
        : layout.chatInput.contains(position)
        ? DemoFocus.chat
        : DemoFocus.none;
    if (focus != state.focus) _scene.typed = '';
    state.focus = focus;
    for (var i = 0; i < mockDemoLaunchFiles.length; i++) {
      if (layout.fileTile(i).contains(position)) state.selectedFile = i;
    }
  }

  @override
  void sendMouseWheel(double dx, double dy, {bool pixels = true}) {
    if (!_acceptsInput) return;
    _log(
      'wheel ${dx.toStringAsFixed(1)},${dy.toStringAsFixed(1)} ${pixels ? 'px' : 'lines'}',
    );
    _scene
      ..wheelX += dx
      ..wheelY += dy
      ..wheelInPixels = pixels
      ..lastEvent = 'wheel';
  }

  final _scrollEvents = <({double dx, double dy, ScrollPhase? phase, MomentumPhase? momentum})>[];

  /// Pixel scroll frames accepted by this session in send order.
  List<({double dx, double dy, ScrollPhase? phase, MomentumPhase? momentum})>
  get debugScrollEvents => List.unmodifiable(_scrollEvents);

  @override
  void sendScroll(
    double dx,
    double dy, {
    ScrollPhase? phase,
    MomentumPhase? momentum,
  }) {
    if (!_acceptsInput) return;
    _scrollEvents.add((dx: dx, dy: dy, phase: phase, momentum: momentum));
    sendMouseWheel(dx, dy);
  }

  @override
  void sendKey(int hidUsage, bool down, {String? character}) {
    if (!_acceptsInput) return;
    if (down) {
      _releasedKeys.remove(hidUsage);
    } else if (_releasedKeys.remove(hidUsage)) {
      return;
    }
    hidUsage = _mapShortcut(hidUsage);
    _log(
      "key 0x${hidUsage.toRadixString(16)} ${down ? 'down' : 'up'}${character == null ? '' : " '$character'"}",
    );
    if (down) {
      _keysDown.add(hidUsage);
    } else {
      _keysDown.remove(hidUsage);
    }
    _scene.keysDown = _keysDown.length;
    final name = _keyName(hidUsage);
    _scene.lastEvent = 'key $name';
    _terminal(
      'key $name ${down ? 'down' : 'up'}${character == null ? '' : ' "$character"'}',
    );
    if (!down) return;
    final usage = hidUsage & 0xFFFF;
    if (usage == 0x2A) {
      if (_scene.typed.isNotEmpty) {
        _scene.typed = _scene.typed.substring(0, _scene.typed.length - 1);
      }
    } else if (usage == 0x28) {
      _terminal('\$ ${_scene.typed}');
      if (options.demoData != null) {
        if (_scene.demo.focus == DemoFocus.chat && _scene.typed.isNotEmpty) {
          _scene.demo.sent.add(_scene.typed);
        }
        if (_scene.demo.focus != DemoFocus.search) _scene.typed = '';
      } else {
        _scene.typed = '';
      }
    } else if ((character ?? _demoCharacter(usage)) case final typed?
        when typed.isNotEmpty && typed.codeUnitAt(0) >= 32 && typed.codeUnitAt(0) != 127) {
      _scene.typed += typed;
    }
  }

  /// The letter, digit or space of a key press on a US layout. Only the public
  /// demonstration uses it, so that keys without a character still type.
  String? _demoCharacter(int usage) {
    if (options.demoData == null) return null;
    if (usage >= 0x04 && usage <= 0x1D) return String.fromCharCode(0x61 + usage - 0x04);
    if (usage >= 0x1E && usage <= 0x26) return String.fromCharCode(0x31 + usage - 0x1E);
    return switch (usage) {
      0x27 => '0',
      0x2C => ' ',
      _ => null,
    };
  }

  @override
  void sendText(String text) {
    if (!_acceptsInput || _inputMethodMode == InputMethodMode.remote) return;
    _log('text $text');
    _scene
      ..typed += text
      ..lastEvent = 'text';
    _terminal('text "$text"');
  }

  @override
  Future<void> sendCtrlAltDel() async {
    if (!_acceptsInput) return;
    _log('ctrl-alt-del');
    _scene
      ..flash = 'Ctrl+Alt+Del received'
      ..flashUntil = _elapsed.inMilliseconds / 1000.0 + 1.5
      ..lastEvent = 'ctrl-alt-del';
    _terminal('ctrl-alt-del received');
  }

  @override
  Future<void> releaseAllKeys() async => _releaseKeys();

  int _mapShortcut(int usage) {
    if (!_macShortcutMapping ||
        peerPlatform != DevicePlatform.macos ||
        options.platform == DevicePlatform.macos) {
      return usage;
    }
    return switch (usage) {
      0x700e0 || 0x700e4 => usage + 3,
      0x700e3 || 0x700e7 => usage - 3,
      _ => usage,
    };
  }

  void _releaseKeys() {
    if (_closed) return;
    _log('release-all');
    if (peerPlatform == DevicePlatform.macos && options.platform != DevicePlatform.macos) {
      _releasedKeys.addAll(_keysDown.map(_mapShortcut));
    }
    _keysDown.clear();
    _scene.keysDown = 0;
    _terminal('all keys released');
  }

  static String _keyName(int hid) {
    final u = hid & 0xFFFF;
    if (u >= 0x04 && u <= 0x1D) return String.fromCharCode(0x41 + u - 0x04);
    if (u >= 0x1E && u <= 0x26) return String.fromCharCode(0x31 + u - 0x1E);
    const names = {
      0x27: '0',
      0x28: 'Enter',
      0x29: 'Escape',
      0x2A: 'Backspace',
      0x2B: 'Tab',
      0x2C: 'Space',
      0x4F: 'Right',
      0x50: 'Left',
      0x51: 'Down',
      0x52: 'Up',
      0xE0: 'LeftCtrl',
      0xE1: 'LeftShift',
      0xE2: 'LeftAlt',
      0xE3: 'LeftMeta',
      0xE4: 'RightCtrl',
      0xE5: 'RightShift',
      0xE6: 'RightAlt',
      0xE7: 'RightMeta',
    };
    return names[u] ?? '0x${hid.toRadixString(16)}';
  }

  MockSecondScreen? _secondScreen;
  SecondScreenSession? _companion;
  final _companionChanges = StreamController<bool>.broadcast();

  void configureSecondScreen(MockSecondScreen api) => _secondScreen = api;

  @override
  bool get peerCanBeSecondScreen =>
      !_closed &&
      peerPlatform == DevicePlatform.macos &&
      grantedPermissions.containsAll({SessionPermission.view, SessionPermission.input}) &&
      (_secondScreen?.hostSupport.supported ?? false);

  @override
  Stream<bool> get peerSecondScreenChanges async* {
    yield _companion != null;
    yield* _companionChanges.stream;
  }

  @override
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side}) async {
    if (!on) {
      final companion = _companion;
      _companion = null;
      await companion?.stop();
      if (!_companionChanges.isClosed) _companionChanges.add(false);
      return;
    }
    if (!peerCanBeSecondScreen) throw const KdError(KdErrorCode.secondScreenUnsupported);
    if (_companion case final live?) {
      if (side != null) await live.setSide(side);
      return;
    }
    final created = await _secondScreen!.startCompanion(peerId, peerName, side);
    if (_closed) {
      await created.stop();
      return;
    }
    _companion = created;
    _companionChanges.add(true);
    unawaited(
      created.phase.firstWhere((phase) => phase == SecondScreenPhase.ended).then((_) {
        if (_companion?.id != created.id) return;
        _companion = null;
        if (!_companionChanges.isClosed) _companionChanges.add(false);
      }),
    );
  }

  // Lifecycle --------------------------------------------------------------

  /// Pretends the remote user ended the session.
  void simulateRemoteDisconnect() => _finish('remote');

  /// Pretends the other computer never came back after a restart.
  void simulateRestartTimeout() => _finish(KdErrorCode.timeout);

  /// Pretends the person at the other computer pressed Disconnect.
  void simulateHostDisconnect() => _finish(KdErrorCode.disconnectedByHost);

  /// Pretends another controller of the same computer disconnected this session.
  void simulateParticipantDisconnect(String by) =>
      _finish(KdErrorCode.disconnectedByParticipant, by: by);

  /// Pretends the other computer's app or service quit, or the machine shut down.
  void simulateHostShutdown() => _finish(KdErrorCode.hostShutdown);

  /// Pretends a server or administrator policy ended the session.
  void simulateEndedByPolicy() => _finish(KdErrorCode.endedByPolicy);

  /// Pretends the remote user copied [text].
  void simulateClipboardReceived(String text) => clipboard.simulateReceived(text);

  /// Pretends the remote user wrote a chat message.
  void simulateRemoteChat(String text) {
    chat.simulateRemote(text);
    if (mockGroupChat.state.joined != null) mockGroupChat.simulateMessage(0, text);
  }

  @override
  Future<void> close() async => _finish('local');

  void _finish(String reason, {String? by}) {
    if (_closed) return;
    simulateMatchWindowEnd();
    simulateAppViewEnd(AppViewEndReason.disconnected);
    _setState(SessionState(SessionStateKind.closed, closeReason: reason, closedBy: by));
    _closed = true;
    unawaited(setPeerAlsoSecondScreen(false).whenComplete(_companionChanges.close));
    _gameMode.value = const GameModeStatus();
    _gameMode.dispose();
    _syncInputSource();
    _frameTimer?.cancel();
    _frameTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    setRemoteCursorMotion(false);
    disposeAssistance();
    disposeAnnotation();
    disposeTunnel();
    files.dispose();
    mockCollaboration.dispose();
    unawaited(mockGroupChat.dispose());
    chat.dispose();
    clipboard.dispose();
    _workspace?.dispose();
    for (final source in _displayFrames.values) {
      source.close();
    }
    _displayFrames.clear();
    // The last frame images are left to the garbage collector: a widget may
    // still paint them in the frame that shows the closed state.
    for (final c in <StreamController<Object?>>[
      _stateController,
      _statsController,
      _displaysController,
      _activeDisplayController,
      _subscriptionChanges,
      _virtualAvailability,
      _displayFailures,
      _displayRecoveries,
      _matchWindowEvents,
      _appViewEvents,
      _appWindowEvents,
      _appWindowListEvents,
      _appNotifications,
      _appBadgeEvents,
      _appBadgesEvents,
      _frames,
      _cursorController,
      _viewOnlyController,
      _inputSourceChanges,
      _linkController,
      _hostInputController,
      _elevationChanges,
      _windowsChanges,
    ]) {
      unawaited(c.close());
    }
  }

  /// True after [close] or a remote disconnect.
  bool get isClosed => _closed;
}

class _MockAppView {
  _MockAppView(this.id, this.catalogId, this.mode);

  final int id;
  final int catalogId;
  MatchWindowSize mode;
  AppViewDisplay? display;
  AppViewEndReason? endReason;
  bool? keyMapping;
  AppViewWindows? windows;
  final streamOfWindow = <int, int>{};
  final excludedWindows = <int>{};
}

class _MockDisplayFrames {
  _MockDisplayFrames(this.scene, this.options, this.draw);

  final DesktopScene scene;
  final MockOptions options;
  final ui.Image Function() draw;
  Timer? _timer;
  ui.Image? latest;
  ui.Image? _previous;

  late final StreamController<ui.Image> controller = StreamController.broadcast(
    onListen: () {
      scheduleMicrotask(render);
      if (options.animate) {
        _timer = Timer.periodic(
          Duration(microseconds: 1000000 ~/ math.max(1, options.frameRate)),
          (_) => render(),
        );
      }
    },
    onCancel: () {
      _timer?.cancel();
      _timer = null;
    },
  );

  void render() {
    if (controller.isClosed) return;
    _previous?.dispose();
    _previous = latest;
    latest = draw();
    if (controller.hasListener) controller.add(latest!);
  }

  void close() {
    _timer?.cancel();
    unawaited(controller.close());
  }
}
