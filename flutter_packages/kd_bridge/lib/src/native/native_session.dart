import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, listEquals, mapEquals;
import 'package:flutter/scheduler.dart';

import '../../kd_bridge.dart';
import '../group_chat_store.dart';
import '../shared_annotation_store.dart';
import 'generated/api.dart' as rust;
import 'native_annotation.dart';
import 'native_app_view.dart';
import 'native_app_view_activity.dart';
import 'native_app_view_input.dart';
import 'native_app_view_windows.dart';
import 'native_assistance.dart' show nativeMatchedDisplay;
import 'native_chat.dart';
import 'native_collaboration.dart';
import 'native_elevation.dart';
import 'native_features.dart';
import 'native_group_chat.dart';
import 'native_second_screen.dart';
import 'native_unsupported.dart';
import 'native_workspace.dart';

/// Converts the generated exception into the application's stable error type.
Future<T> nativeCall<T>(Future<T> Function() operation) async {
  try {
    return await operation();
  } on rust.BridgeError catch (error) {
    throw KdError.withRetryAfter(error.code, error.retryAfter, error.message);
  }
}

LinkPath? nativeLinkPath(Object? value) => switch (value) {
  'direct' => LinkPath.direct,
  'relay-quic' || 'relay_quic' || 'relayQuic' => LinkPath.relayQuic,
  'relay-ws' || 'relay_ws' || 'relayWs' => LinkPath.relayWs,
  _ => null,
};

DirectRoute? nativeDirectRoute(Object? value) => switch (value) {
  'lan' => DirectRoute.lan,
  'overlay' => DirectRoute.overlay,
  'internet' => DirectRoute.internet,
  _ => null,
};

class _PenMotion {
  _PenMotion(this.sample);

  PenSample sample;
}

/// Tracks the session texture and the per-display textures shared by its views.
class NativeRemoteSession
    implements
        RemoteSession,
        SessionChannels,
        SessionAssistance,
        SessionAnnotationAccess,
        SessionSharedAnnotationProvider,
        SessionCollaborationProvider,
        SessionGroupChatProvider,
        SessionElevationAccess,
        SessionHealth,
        SessionWindowsAccess,
        SessionWorkspaceAccess,
        SessionCursorFollowAccess,
        SessionBackgroundAccess,
        SessionInputMethodAccess,
        SessionGameModeAccess,
        SecondScreenPenAccess,
        SessionVideoCodecAccess,
        SessionDisplayTextureRetention,
        SessionFrameGeometry,
        DesktopClipboardAccess,
        MatchWindowAccess,
        AppViewAccess,
        AppViewWindowsAccess,
        AppViewStagePresentation,
        AppViewInputAccess,
        AppViewActivityAccess {
  NativeRemoteSession(
    this.info, {
    required bool viewOnly,
    bool deferDisplaySelection = false,
    this.supportsPen = false,
    required KeyboardMode keyboardMode,
    Future<void> Function({required String sessionId, required String payload})? assistanceCall,
  }) : _id = info.sessionId,
       _assistanceCall = assistanceCall ?? rust.assistanceCall,
       _viewOnly = viewOnly || !info.inputAllowed {
    _syncInputSettings();
    _updateGameMode(info.gameMode);
    _syncVideoCodecs();
    _grants = info.permissions.map(SessionPermission.values.byName).toSet();
    _keyboardMode = keyboardMode;
    _displays = info.displays.map(_display).toList(growable: false);
    if (!deferDisplaySelection) {
      _active =
          _displays.where((display) => display.primary).firstOrNull?.id ??
          _displays.firstOrNull?.id;
    }
    _displayIds = [?_active];
    _canAddVirtualDisplay = info.canAddVirtualDisplay ?? false;
    _stats = _initialStats(info);
    _clipboard = NativeClipboard(
      _feature,
      appManaged: info.appManagedClipboard ?? false,
      sendContent: (content) =>
          nativeCall(() => rust.clipboardSend(sessionId: _id, content: content)),
    );
    _files = NativeFiles(_feature);
    _chat = NativeChat((text) => command('chat', text: text));
    _attachWorkspace();
  }

  final _companionChanges = StreamController<bool>.broadcast();
  @override
  final bool supportsPen;
  _PenMotion? _pendingPenMotion;

  @override
  void sendPen(PenSample sample) {
    if (!supportsPen || !_acceptsInput) return;
    final movement = sample.phase == PenPhase.move || sample.phase == PenPhase.hover;
    final queued = _pendingPenMotion;
    if (movement && queued?.sample.phase == sample.phase) {
      queued!.sample = sample;
      return;
    }
    // A contact transition closes the motion slot. A subsequent hover or move
    // cannot overwrite a sample waiting on the other side of that transition.
    final pending = movement ? _PenMotion(sample) : null;
    _pendingPenMotion = pending;
    _observeInput(
      _orderedCommand('pen', () {
        if (identical(_pendingPenMotion, pending)) _pendingPenMotion = null;
        final latest = pending?.sample ?? sample;
        return nativeCall(
          () => rust.sessionCommand(
            sessionId: sessionId,
            command: rust.SessionCommand(
              kind: 'pen',
              x: latest.position.dx,
              y: latest.position.dy,
              code: latest.phase.index + 1,
              down: false,
              text: jsonEncode([latest.pressure, latest.tiltX, latest.tiltY]),
            ),
          ),
        );
      }, windowsEpoch: _windowsEpoch),
    );
  }

  bool _companionAvailable = false;
  bool _companionEnabled = false;

  @override
  bool get peerCanBeSecondScreen => _companionAvailable && !_state.isClosed;

  @override
  Stream<bool> get peerSecondScreenChanges async* {
    yield _companionEnabled;
    yield* _companionChanges.stream;
  }

  void _updateCompanion(Map<String, dynamic> state) {
    _companionAvailable = state['available'] == true;
    final enabled = state['enabled'] == true;
    if (_companionEnabled == enabled) return;
    _companionEnabled = enabled;
    if (!_companionChanges.isClosed) _companionChanges.add(enabled);
  }

  @override
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side}) async {
    final state =
        await callSecondScreen(
              'companion',
              {'id': sessionId, 'enabled': on, 'side': side?.name},
            )
            as Map<String, dynamic>;
    _updateCompanion(state);
  }

  final _gameMode = ValueNotifier(const GameModeStatus());

  @override
  ValueListenable<GameModeStatus> get gameModeState => _gameMode;

  @override
  int? get nativeInputHandle => _state.isClosed ? null : info.nativeInputHandle;

  @override
  Future<void> updateGameMode(bool enabled, int fps) {
    if (_state.isClosed) {
      return Future.error(const KdError('closed', 'The remote session has closed'));
    }
    return nativeCall(
      () => rust.setGameMode(sessionId: _id, enabled: enabled, targetFps: fps),
    );
  }

  void _updateGameMode(rust.GameModeInfo? mode) {
    _gameMode.value = mode == null
        ? const GameModeStatus()
        : GameModeStatus(
            supported: mode.supported,
            suggested: mode.suggested,
            enabled: mode.enabled,
            targetFps: mode.targetFps,
            maxBitrateKbps: mode.maxBitrateKbps,
            relativeMouseSupported: mode.relativeMouseSupported,
          );
  }

  late final _collaboration = NativeSessionCollaboration(
    (request) => nativeCall(() => rust.featureCall(sessionId: _id, payload: jsonEncode(request))),
    _assist,
  );

  @override
  SessionCollaborationAccess get sessionCollaboration => _collaboration;

  final _sharedAnnotations = SharedAnnotationStore();
  @override
  SharedAnnotationView get annotationView => _sharedAnnotations;

  late final _groupChat = GroupChatStore(_sendGroupChat);
  @override
  SessionGroupChatAccess get sessionGroupChatAccess => _groupChat;

  Future<void> _sendGroupChat(String text) async {
    final joined = _groupChat.state.joined;
    if (joined == null) throw const KdError('permission_denied', 'Chat is unavailable');
    final bytes = utf8.encode(text);
    if (bytes.length > 65536) {
      throw const KdError('invalid_argument', 'Chat message exceeds the limit');
    }
    await nativeCall(
      () => rust.featureCall(
        sessionId: _id,
        payload: jsonEncode({
          'kind': 'group_chat_send',
          'generation': joined.generation,
          'data': base64Encode(bytes),
        }),
      ),
    );
  }

  static SessionStats _initialStats(rust.SessionInfo info) => SessionStats(
    path: nativeLinkPath(info.path) ?? LinkPath.direct,
    directRoute: nativeDirectRoute(info.directRoute),
    bytesSent: info.bytesSent ?? 0,
    bytesReceived: info.bytesReceived ?? 0,
  );

  rust.SessionInfo info;
  final String _id;
  List<VideoCodec> _availableVideoCodecs = const [];
  VideoCodec _preferredVideoCodec = VideoCodec.auto;
  Future<void> _videoCodecOrder = Future.value();

  void _syncVideoCodecs() {
    final codecs = VideoCodec.values.asNameMap();
    final choices = info.videoCodecs?.available ?? const <String>[];
    _availableVideoCodecs = List.unmodifiable(
      choices
          .map((name) => codecs[name])
          .nonNulls
          .where((codec) => codec != VideoCodec.auto)
          .toSet(),
    );
    _preferredVideoCodec = codecs[info.videoCodecs?.preferred] ?? VideoCodec.auto;
  }

  @override
  List<VideoCodec> get availableVideoCodecs => _availableVideoCodecs;

  @override
  VideoCodec get preferredVideoCodec => _preferredVideoCodec;

  @override
  bool get supportsVideoCodecSwitch => info.videoCodecs?.supportsSwitch ?? false;

  @override
  Future<VideoCodecSwitchResult> setPreferredVideoCodec(VideoCodec codec) {
    final next = _videoCodecOrder.then((_) async {
      final outcome = await _feature({'kind': 'set_preferred_video_codec', 'codec': codec.name});
      final result = switch (outcome) {
        'sent' => VideoCodecSwitchResult.sent,
        'next_connection' => VideoCodecSwitchResult.nextConnection,
        _ => throw const KdError('network', 'Invalid video codec preference response'),
      };
      _preferredVideoCodec = codec;
      return result;
    });
    _videoCodecOrder = next.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return next;
  }

  final Future<void> Function({
    required String sessionId,
    required String payload,
  })
  _assistanceCall;
  final _annotationEvents = StreamController<AnnotationState>.broadcast();
  AnnotationState _annotation = const AnnotationState();
  Future<void> _annotationOrder = Future.value();

  @override
  AnnotationState get annotationState => _annotation;

  @override
  Stream<AnnotationState> get annotationChanges => _annotationEvents.stream;

  Future<void> _annotationCall(Map<String, Object?> request, {bool requireDrawing = true}) {
    final revision = _annotation.revision;
    final next = _annotationOrder.then((_) async {
      if (_annotation.revision != revision ||
          _annotation.closed ||
          (requireDrawing ? !_annotation.available : !_annotation.supported)) {
        throw KdError(
          _annotation.supported ? KdErrorCode.permissionDenied : 'unsupported',
          'Annotation is unavailable',
        );
      }
      await _feature(request);
    });
    _annotationOrder = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  static Map<String, double> _annotationPoint(AnnotationPoint p) => {'x': p.x, 'y': p.y};

  @override
  Future<void> startAnnotation({
    required int displayId,
    required AnnotationStyle style,
    required AnnotationPoint point,
  }) => _annotationCall({
    'kind': 'annotation_start',
    'display_id': displayId,
    'tool': style.tool.name,
    'rgba': style.rgba,
    'width_px': style.widthPx,
    'fade_after_ms': style.fadeAfter.inMilliseconds,
    'point': _annotationPoint(point),
  });

  @override
  Future<void> addAnnotationPoints(List<AnnotationPoint> points) => _annotationCall({
    'kind': 'annotation_points',
    'points': points.map(_annotationPoint).toList(),
  });

  @override
  Future<void> endAnnotation() => _annotationCall({'kind': 'annotation_end'});

  @override
  Future<void> clearAnnotations() => _annotationCall(
    {'kind': 'annotation_clear'},
    requireDrawing: !_sharedAnnotations.supported,
  );

  @override
  Future<void> clearMyAnnotations() =>
      _annotationCall({'kind': 'annotation_clear_mine'}, requireDrawing: false);

  @override
  Future<void> closeAnnotations() => _annotationCall({'kind': 'annotation_close'});

  void _updateAnnotation(AnnotationState value) {
    _annotation = value;
    _annotationEvents.add(value);
  }

  final _assistanceEvents = StreamController<AssistanceState>.broadcast();
  final _elevation = NativeElevation();
  final _windowsSessionChanges = StreamController<WindowsSessionsState>.broadcast();
  WindowsSessionsState _windowsSessions = const WindowsSessionsState(
    WindowsSessionPhase.unsupported,
  );
  String _windowsEpoch = '0';
  int _windowsUpdates = 0;
  bool _requestingElevation = false;
  final _permissionEvents = StreamController<Set<SessionPermission>>.broadcast();
  AssistanceState _assistanceState = const AssistanceState();
  late Set<SessionPermission> _grants;
  final _linkChanges = StreamController<LinkStatus>.broadcast();
  final _inputChanges = StreamController<HostInputStatus>.broadcast();
  final _macosScreenLockChanges = StreamController<bool?>.broadcast();
  LinkStatus _link = LinkStatus.good;
  HostInputStatus _hostInput = const HostInputStatus.ok();
  bool? _macosScreenLocked;
  @override
  LinkStatus get linkStatus => _link;
  @override
  Stream<LinkStatus> get linkStatusChanges => _linkChanges.stream;
  @override
  HostInputStatus get hostInputStatus => _hostInput;
  @override
  Stream<HostInputStatus> get hostInputStatusChanges => _inputChanges.stream;
  @override
  bool? get macosScreenLocked => _macosScreenLocked;
  @override
  Stream<bool?> get macosScreenLockedChanges => _macosScreenLockChanges.stream;
  final _states = StreamController<SessionState>.broadcast();
  final _statistics = StreamController<SessionStats>.broadcast();
  final _displayEvents = StreamController<List<RemoteDisplay>>.broadcast();
  final _activeEvents = StreamController<int?>.broadcast();
  final _viewOnlyEvents = StreamController<bool>.broadcast();
  SessionState _state = const SessionState(SessionStateKind.connected);
  late SessionStats _stats;
  late List<RemoteDisplay> _displays;
  int? _active;
  late List<int> _displayIds;
  late bool _canAddVirtualDisplay;
  Map<int, int> _displayTextures = const {};
  final _presentedDisplays = <int, int>{};
  ui.Size? _presentedFrameSize;
  final _framePresentationEvents = StreamController<void>.broadcast();
  bool? _reportsFramePresentation;
  final _displaySubscriptions = StreamController<List<int>>.broadcast();
  final _displayTextureEvents = StreamController<Map<int, int>>.broadcast();
  final _displayFailures = StreamController<DisplayStreamFailure>.broadcast();
  final _displayRecoveries = StreamController<int>.broadcast();
  final _virtualDisplayAvailability = StreamController<bool>.broadcast();
  final _matchWindowEvents = StreamController<MatchWindowState>.broadcast();
  MatchWindowState _matchWindowState = const MatchWindowState();
  int _matchGeneration = 0;
  int _matchSubscriptionGeneration = 0;
  bool _matchingWindow = false;

  @override
  bool get supportsMultipleDisplays => info.supportsMultipleDisplays ?? false;
  @override
  bool get canAddVirtualDisplay => _canAddVirtualDisplay;
  @override
  Stream<bool> get virtualDisplayAvailabilityChanges => _virtualDisplayAvailability.stream;
  @override
  List<int> get subscribedDisplayIds => List.unmodifiable(_displayIds);
  @override
  Stream<List<int>> get displaySubscriptionChanges => _displaySubscriptions.stream;
  @override
  int? textureIdForDisplay(int displayId) =>
      _displayTextures[displayId] ?? (displayId == _active ? textureId : null);

  @override
  bool? hasPresentedFrame({int? displayId}) {
    if (_reportsFramePresentation == false) return null;
    if (displayId == null) return _presentedDisplays.containsKey(textureId);
    return _presentedDisplays[textureIdForDisplay(displayId)] == displayId;
  }

  @override
  Stream<void> get framePresentationChanges => _framePresentationEvents.stream;

  @override
  ui.Size? get presentedFrameSize => _presentedFrameSize;

  @override
  Stream<Map<int, int>> get displayTextureChanges => _displayTextureEvents.stream;
  @override
  Stream<ui.Image>? framesForDisplay(int displayId) => null;
  @override
  ui.Image? latestFrameForDisplay(int displayId) => null;
  @override
  Stream<DisplayStreamFailure> get displayFailures => _displayFailures.stream;
  @override
  Stream<int> get displayRecoveries => _displayRecoveries.stream;
  @override
  MatchWindowState get matchWindowState => _matchWindowState;
  @override
  Stream<MatchWindowState> get matchWindowChanges => _matchWindowEvents.stream;

  void _setMatchWindowState(MatchWindowState value) {
    _matchWindowState = value;
    _matchWindowEvents.add(value);
  }

  late final NativeAppView _appView = NativeAppView(_feature);
  @override
  AppViewState get appViewState => _appView.state;
  @override
  Stream<AppViewState> get appViewChanges => _appView.changes;
  @override
  Future<List<WorkspaceApp>> listAppViewApps() => _appView.listApps();
  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) => _appView.listChoices(appId);
  @override
  Future<AppViewDisplay> startAppViewSelected(
    int appId,
    MatchWindowSize size,
    AppViewWindowSelection selection, {
    bool seamless = false,
    bool takeOver = false,
  }) => _appView.start(
    takeOver ? 'take_over_app_view' : 'start_app_view',
    appId,
    size,
    seamless: seamless,
    selection: selection,
  );
  @override
  Future<void> openAppViewWindows(int appViewId, AppViewWindowSelection selection) =>
      _appView.openWindows(appViewId, selection);
  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) => _appView.start('start_app_view', appId, size, seamless: seamless);
  @override
  Future<AppViewDisplay> takeOverAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) => _appView.start('take_over_app_view', appId, size, seamless: seamless);
  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) =>
      _appView.resize(size, appViewId: appViewId);
  @override
  Future<void> endAppView({int? appViewId}) => _appView.end(appViewId: appViewId);
  @override
  Future<void> focusAppViewDisplay(int? displayId) => _appView.focus(displayId);
  @override
  Future<AppViewKeyMapping?> setAppViewKeyMapping(bool enabled, {int? appViewId}) =>
      _appView.setKeyMapping(enabled, appViewId: appViewId);

  late final NativeAppViewWindows _appWindows = NativeAppViewWindows(_feature);
  @override
  AppViewWindows? get appViewWindows => _appWindows.current;
  @override
  Stream<AppViewWindows?> get appViewWindowChanges => _appWindows.changes;
  @override
  Map<int, AppViewWindows> get appViewWindowLists => _appWindows.lists;
  @override
  Stream<Map<int, AppViewWindows>> get appViewWindowListChanges => _appWindows.listChanges;
  @override
  Future<AppViewWindow?> operateAppViewWindow(
    int windowId,
    AppViewWindowAction action, {
    int? widthPx,
    int? heightPx,
    int? appViewId,
  }) => _appWindows.operate(
    windowId,
    action,
    widthPx: widthPx,
    heightPx: heightPx,
    appViewId: appViewId,
  );
  @override
  Future<void> reportAppViewWindowVisibility(
    int windowId,
    int streamId,
    bool visible, {
    AppViewWindowPresence? presence,
  }) => _appWindows.reportVisibility(windowId, streamId, visible, presence: presence);
  @override
  Future<void> setAppViewWindowsSubscribed(
    List<int> windowIds, {
    int? appViewId,
    required bool subscribed,
  }) async {
    await _feature({
      'kind': 'set_app_view_windows_subscribed',
      'app_view_id': ?appViewId,
      'window_ids': windowIds,
      'subscribed': subscribed,
    });
  }

  @override
  Future<void> refreshAppViewWindow(int streamId) async {
    await _feature({'kind': 'refresh_app_view_window', 'stream_id': streamId});
  }

  @override
  Future<bool> probeAppViewDrag(int streamId, int x, int y, {int? windowId}) =>
      _appWindows.probeDrag(streamId, x, y, windowId: windowId);
  @override
  Future<void> sendAppViewPointer(int streamId, int x, int y, AppViewPointerEvent event) =>
      _appWindows.sendPointer(streamId, x, y, event);

  final _appStageFrames = <int, AppViewStageFrame>{};
  final _appStageFrameEvents = StreamController<void>.broadcast();
  @override
  Stream<void> get appStageFrameChanges => _appStageFrameEvents.stream;
  @override
  AppViewStageFrame? appStageFrame(int streamId) => _appStageFrames[streamId];

  final NativeAppViewActivity _appActivity = NativeAppViewActivity();
  @override
  late final NativeAppViewInput appViewInput = NativeAppViewInput(_feature);
  @override
  Stream<AppViewNotification> get appViewNotifications => _appActivity.notifications;
  @override
  String? get appViewBadge => _appActivity.badge;
  @override
  Stream<String?> get appViewBadgeChanges => _appActivity.badgeChanges;
  @override
  Map<int, String> get appViewBadges => _appActivity.badges;
  @override
  Stream<Map<int, String>> get appViewBadgesChanges => _appActivity.badgesChanges;

  void _setVirtualDisplayAvailable(bool value) {
    if (_canAddVirtualDisplay == value) return;
    _canAddVirtualDisplay = value;
    _virtualDisplayAvailability.add(value);
  }

  void _setDisplaySubscriptions(List<int> ids) {
    if (!listEquals(ids, _displayIds)) {
      _displayIds = List.of(ids);
      final before = _appStageFrames.length;
      _appStageFrames.removeWhere((id, _) => !ids.contains(id));
      if (before != _appStageFrames.length) _appStageFrameEvents.add(null);
      _displaySubscriptions.add(subscribedDisplayIds);
    }
    final current = ids.firstOrNull;
    if (_active != current) {
      _active = current;
      _activeEvents.add(current);
    }
  }

  void _setDisplayTextures(Map<int, int> textures) {
    if (mapEquals(textures, _displayTextures)) return;
    for (final id in _displayTextures.values) {
      if (!textures.containsValue(id)) _presentedDisplays.remove(id);
    }
    _displayTextures = Map.unmodifiable(textures);
    _displayTextureEvents.add(_displayTextures);
    _framePresentationEvents.add(null);
  }

  bool _viewOnly;
  late KeyboardMode _keyboardMode;
  late bool _macShortcutMapping;
  late InputMethodMode _inputMethodMode;

  void _syncInputSettings() {
    _macShortcutMapping = info.macShortcutMapping;
    _inputMethodMode = info.remoteInputMethod ? InputMethodMode.remote : InputMethodMode.local;
  }

  RemoteInputSource? _remoteInputSource;
  final _inputSourceChanges = StreamController<RemoteInputSource?>.broadcast();
  QualityPreset _quality = QualityPreset.auto;
  late final NativeClipboard _clipboard;
  late final NativeFiles _files;
  final _terminals = <String, NativeTerminal>{};
  final _earlyTerminal = <String, List<Map<String, dynamic>>>{};
  final _forwards = <String, NativePortForward>{};
  final _cursorEvents = StreamController<RemoteCursor>.broadcast();
  RemoteCursor _cursor = const RemoteCursor(visible: false);
  int _cursorGeneration = 0;
  @override
  bool get cursorFollow => info.cursorFollow;

  @override
  Future<void> setBackground(bool background) => command('background', down: background);
  Future<dynamic> _feature(Map<String, Object?> request) => featureCall(sessionId, request);

  @override
  WindowsSessionsState get windowsSessions => _windowsSessions;

  @override
  Stream<WindowsSessionsState> get windowsSessionChanges => _windowsSessionChanges.stream;

  bool get _windowsDesktopReady =>
      !windowsSessions.supported || windowsSessions.phase == WindowsSessionPhase.active;

  Future<void> refreshWindowsSessions() async {
    if (info.peerPlatform != 'windows' || _state.isClosed) return;
    final generation = _windowsUpdates;
    try {
      final state = await _feature({'kind': 'windows_session_state'}) as Map<String, dynamic>;
      if (!_state.isClosed && generation == _windowsUpdates) {
        _updateWindowsSessions(state);
      }
    } on KdError catch (error) {
      if (error.code != 'unsupported' && error.code != 'closed') rethrow;
    }
  }

  @override
  Future<void> selectWindowsSession(WindowsSessionCandidate candidate) async {
    if (!windowsSessions.supported) {
      throw const KdError(
        'unsupported',
        'Windows session selection is unavailable',
      );
    }
    await _feature({
      'kind': 'windows_session_select',
      'id': candidate.id,
      'key': candidate.key,
    });
    await refreshWindowsSessions();
  }

  void _updateWindowsSessions(Map<String, dynamic> state) {
    final epoch = state['epoch'] as String;
    if (_windowsEpoch != epoch) {
      _windowsEpoch = epoch;
      _modifiers.clear();
      _translatedKeys.clear();
      _resetCursor();
      _files.receive('[]');
      for (final terminal in _terminals.values) {
        terminal.dispose();
      }
      _terminals.clear();
      _earlyTerminal.clear();
    }
    _windowsUpdates++;
    _windowsSessions = WindowsSessionsState(
      WindowsSessionPhase.values.byName(state['phase'] as String),
      candidates: List.unmodifiable(
        (state['candidates'] as List).cast<Map<String, dynamic>>().map(
          _windowsCandidate,
        ),
      ),
      current: state['current'] == null
          ? null
          : _windowsCandidate(state['current'] as Map<String, dynamic>),
    );
    _windowsSessionChanges.add(_windowsSessions);
  }

  static WindowsSessionCandidate _windowsCandidate(
    Map<String, dynamic> value,
  ) => WindowsSessionCandidate(
    id: value['id'] as int,
    key: value['key'] as String,
    kind: WindowsSessionKind.values.byName(value['kind'] as String),
    connection: WindowsSessionConnection.values.byName(
      value['state'] as String,
    ),
    username: value['username'] as String?,
    logonTime: switch (value['logon_time_ms']) {
      final int time => DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
      _ => null,
    },
  );

  @override
  ElevationState get elevationState => _elevation.state;

  @override
  Stream<ElevationState> get elevationChanges => _elevation.changes.stream;

  @override
  bool get canRequestElevation =>
      !_state.isClosed &&
      !_viewOnly &&
      _grants.contains(SessionPermission.input) &&
      switch (elevationState.phase) {
        ElevationPhase.available ||
        ElevationPhase.rejected ||
        ElevationPhase.failed => elevationState.portable,
        _ => false,
      };

  Future<void> refreshElevation() async {
    if (info.peerPlatform != 'windows' || _state.isClosed) return;
    try {
      final value = await _feature({'kind': 'elevation_state'}) as Map<String, dynamic>;
      if (!_state.isClosed && !_requestingElevation) _elevation.update(value);
    } on KdError {
      // The session can end while its negotiated capabilities are being read.
    }
  }

  @override
  Future<void> requestElevation() async {
    if (_requestingElevation) {
      throw const KdError('busy', 'Administrator mode request is in progress');
    }
    if (!canRequestElevation) {
      throw const KdError('unavailable', 'Administrator mode is unavailable');
    }
    _requestingElevation = true;
    _translatedKeys.clear();
    _modifiers.clear();
    try {
      await _assist({'kind': 'elevate'});
    } on KdError catch (error) {
      if (elevationState.phase != ElevationPhase.failed) {
        _elevation.update({'phase': 'failed', 'reason': error.code});
      }
      rethrow;
    } finally {
      _requestingElevation = false;
    }
  }

  late final NativeChat _chat;
  NativeWorkspace? _workspace;

  @override
  SessionWorkspace? get workspace => _workspace;

  void _attachWorkspace() {
    final previous = _workspace;
    if (previous != null) unawaited(previous.dispose());
    _workspace = info.workspaceCapabilities.isEmpty
        ? null
        : NativeWorkspace(_id, _feature, info.workspaceCapabilities);
  }

  Future<void> _ordered = Future.value();
  Future<void>? _closing;
  final _translatedKeys = <int>{};
  final _modifiers = <int>{};

  static RemoteDisplay _display(rust.DisplayInfo display) => RemoteDisplay(
    id: display.id,
    name: display.name,
    width: display.width,
    height: display.height,
    scale: display.scale,
    primary: display.primary,
    x: display.x ?? 0,
    y: display.y ?? 0,
    logicalX: display.logicalX,
    logicalY: display.logicalY,
    isVirtual: display.isVirtual ?? false,
    kind: switch (display.kind) {
      1 => RemoteDisplayKind.physical,
      2 => RemoteDisplayKind.windowMatch,
      3 => RemoteDisplayKind.remoteVirtual,
      4 => RemoteDisplayKind.workspace,
      5 => RemoteDisplayKind.appView,
      6 => RemoteDisplayKind.appViewWindow,
      _ => null,
    },
    virtualOrdinal: display.virtualOrdinal,
  );

  /// Forwards a small ordered command; no frame payload can be supplied here.
  Future<void> command(
    String kind, {
    double x = 0,
    double y = 0,
    int code = 0,
    bool down = false,
    String text = '',
    int? scrollPhase,
    int? momentumPhase,
    String? windowsEpoch,
  }) {
    _pendingPenMotion = null;
    Future<void> send() => nativeCall(
      () => rust.sessionCommand(
        sessionId: sessionId,
        command: rust.SessionCommand(
          kind: kind,
          x: x,
          y: y,
          code: code,
          down: down,
          text: text,
          scrollPhase: scrollPhase,
          momentumPhase: momentumPhase,
        ),
      ),
    );
    return _orderedCommand(kind, send, windowsEpoch: windowsEpoch);
  }

  Future<void> _orderedCommand(
    String kind,
    Future<void> Function() send, {
    String? windowsEpoch,
  }) {
    const closed = KdError('closed', 'The remote session has closed');
    if (_state.isClosed) return Future.error(closed);
    // A pending input can be waiting for the same link that close must stop.
    if (kind == 'close') return send();
    final matchSensitive = switch (kind) {
      'move' || 'button' || 'wheel' || 'key' || 'text' || 'display' => true,
      _ => false,
    };
    if (matchSensitive && _matchingWindow) return Future.value();
    final matchGeneration = _matchGeneration;
    final next = _ordered.then((_) async {
      if (_closing != null || _state.isClosed) throw closed;
      if (windowsEpoch != null && windowsEpoch != _windowsEpoch) return;
      if (matchSensitive && (_matchingWindow || matchGeneration != _matchGeneration)) return;
      await send();
    });
    _ordered = next.catchError((Object _) {});
    return next;
  }

  bool get _acceptsInput =>
      !_viewOnly &&
      _closing == null &&
      !_state.isClosed &&
      !_assistanceState.waitingRestart &&
      !_requestingElevation &&
      _windowsDesktopReady;

  void _input(
    String kind, {
    double x = 0,
    double y = 0,
    int code = 0,
    bool down = false,
    String text = '',
    int? scrollPhase,
    int? momentumPhase,
  }) {
    if (!_acceptsInput) return;
    _observeInput(
      command(
        kind,
        x: x,
        y: y,
        code: code,
        down: down,
        text: text,
        scrollPhase: scrollPhase,
        momentumPhase: momentumPhase,
        windowsEpoch: _windowsEpoch,
      ),
    );
  }

  void _observeInput(Future<void> input) {
    unawaited(
      input.catchError((Object error) async {
        if (_closing != null || _state.isClosed) return;
        // A failed key-up must never be silently ignored while the link stays live.
        if (error is KdError &&
            (error.code == 'unsupported' ||
                error.code == 'unavailable' && windowsSessions.supported)) {
          return;
        }
        if (error is KdError && error.code == 'permission_denied') {
          _viewOnly = true;
          _viewOnlyEvents.add(true);
          return;
        }
        await close();
      }),
    );
  }

  /// Consumes only native state, chat and statistics notifications.
  void handleEvent(rust.NativeEvent event) {
    if (_state.isClosed) return;
    switch (event.kind) {
      case 'second_screen_companion':
        _updateCompanion(jsonDecode(event.text) as Map<String, dynamic>);

      case 'game_mode':
        _updateGameMode(event.gameMode);
      case 'collaboration_state' ||
          'collaboration_holder_position' ||
          'collaboration_pointer' ||
          'collaboration_signal' ||
          'collaboration_notice':
        _collaboration.receive(event.kind, event.text);
      case 'windows_sessions':
        _updateWindowsSessions(jsonDecode(event.text) as Map<String, dynamic>);
      case 'session_elevation':
        _elevation.receive(event.text);
      case 'workspace_target':
        _workspace?.update(event.text);
      case 'input_source':
        final source = jsonDecode(event.text) as Map<String, dynamic>?;
        _setRemoteInputSource(
          source == null
              ? null
              : RemoteInputSource(
                  id: source['id'] as String,
                  localizedName: source['localized_name'] as String,
                  asciiCapable: source['ascii_capable'] as bool,
                ),
        );
      case 'health':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        final health = LinkHealth.values.byName(value['link'] as String);
        final attempt = value['attempt'] as int?;
        if (_link.health != health || _link.attempt != attempt) {
          _link = LinkStatus(
            health,
            since: health == LinkHealth.good
                ? null
                : (_link.health == health ? _link.since : DateTime.now()),
            attempt: attempt,
          );
          _linkChanges.add(_link);
        }
        final issue = value['input'] as String;
        final input = issue == 'ok'
            ? const HostInputStatus.ok()
            : HostInputStatus.blocked(HostInputIssue.values.byName(issue));
        if (_hostInput != input) {
          _hostInput = input;
          _inputChanges.add(input);
        }
        final locked = value['macosScreenLocked'] as bool?;
        if (_macosScreenLocked != locked) {
          _macosScreenLocked = locked;
          _macosScreenLockChanges.add(locked);
        }
      case 'assistance':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        _assistanceState = AssistanceState(
          audioEnabled: value['audio_enabled'] as bool,
          volume: (value['volume'] as num).toDouble(),
          privacyEnabled: value['privacy_enabled'] as bool,
          privacyBlocksInput: value['privacy_blocks_input'] as bool? ?? false,
          recordingPath: value['recording_path'] as String?,
          recordingRequired: value['recording_required'] as bool,
          waitingRestart: value['waiting_restart'] as bool,
        );
        _assistanceEvents.add(_assistanceState);
      case 'session_annotation':
        _updateAnnotation(nativeAnnotationState(jsonDecode(event.text)) ?? const AnnotationState());
      case 'session_ink':
        final value = jsonDecode(event.text) as Map<String, dynamic>?;
        if (value == null) {
          _sharedAnnotations.reset(supported: false);
        } else if (nativeSharedAnnotation(value) case final update?) {
          _sharedAnnotations.supported = true;
          _sharedAnnotations.apply(update);
        }
      case 'group_chat_state':
        _groupChat.update(nativeGroupChatState(jsonDecode(event.text) as Map<String, dynamic>?));
      case 'group_chat_message':
        _groupChat.receive(nativeGroupChatMessage(jsonDecode(event.text) as Map<String, dynamic>));
      case 'session_permissions':
        _grants = event.permissions.map(SessionPermission.values.byName).toSet();
        _permissionEvents.add(grantedPermissions);
      case 'reconnecting' || 'reconnect_approval' || 'reconnect_authenticating':
        _state = SessionState(switch (event.kind) {
          'reconnecting' => SessionStateKind.connecting,
          'reconnect_authenticating' => SessionStateKind.authenticating,
          _ => SessionStateKind.waitingApproval,
        });
        _states.add(_state);
      case 'reconnected':
        _matchingWindow = false;
        _updateAnnotation(const AnnotationState());
        info = event.session!;
        _updateGameMode(info.gameMode);
        _syncInputSettings();
        _syncVideoCodecs();
        _presentedDisplays.clear();
        _presentedFrameSize = null;
        _setDisplayTextures(const {});
        _appStageFrames.clear();
        _appStageFrameEvents.add(null);
        _setVirtualDisplayAvailable(info.canAddVirtualDisplay ?? false);
        _setMatchWindowState(const MatchWindowState());
        _appView.reset();
        _appWindows.reset();
        _appActivity.reset();
        _resetCursor();
        if (!_requestingElevation && _elevation.state.portable) {
          unawaited(refreshElevation());
        }
        _attachWorkspace();
        _stats = _initialStats(info);
        _statistics.add(_stats);
        _updateDisplays(info.displays);
        final primary =
            _displays.where((display) => display.primary).firstOrNull?.id ??
            _displays.firstOrNull?.id;
        _setDisplaySubscriptions([?primary]);
        _grants = info.permissions.map(SessionPermission.values.byName).toSet();
        _permissionEvents.add(grantedPermissions);
        _viewOnly = _viewOnly || !info.inputAllowed;
        _viewOnlyEvents.add(_viewOnly);
        _quality = QualityPreset.auto;
        _clipboard.reset();
        _files.receive('[]');
        for (final terminal in _terminals.values) {
          terminal.dispose();
        }
        _terminals.clear();
        _earlyTerminal.clear();
        _disposeForwards();
        _state = const SessionState(SessionStateKind.connected);
        _states.add(_state);
        _framePresentationEvents.add(null);
      case 'first_frame':
        final data = jsonDecode(event.text) as Map<String, dynamic>;
        if (data['match_generation'] case final int generation when generation < _matchGeneration) {
          return;
        }
        _reportsFramePresentation = true;
        _presentedDisplays[data['texture_id'] as int] = data['display_id'] as int;
        if (data['width'] case final int width when width > 0 && data['texture_id'] == textureId) {
          if (data['height'] case final int height when height > 0) {
            _presentedFrameSize = ui.Size(width.toDouble(), height.toDouble());
          }
        }
        _framePresentationEvents.add(null);
      case 'app_stage_frame':
        final data = jsonDecode(event.text) as Map<String, dynamic>;
        final display = data['display_id'] as int;
        if (!_displayIds.contains(display)) return;
        final frame = AppViewStageFrame.fromJson(data);
        if ((_appStageFrames[display]?.generation ?? 0) > frame.generation) return;
        _appStageFrames[display] = frame;
        _appStageFrameEvents.add(null);
      case 'stats':
        final stats = event.stats!;
        final displayStats = event.text.isEmpty
            ? const <String, dynamic>{}
            : jsonDecode(event.text) as Map<String, dynamic>;
        _reportsFramePresentation ??= displayStats['first_frame_events'] == true;
        final displayFps = (displayStats['display_fps'] as Map<String, dynamic>?) ?? const {};
        final sizes = (displayStats['display_frame_sizes'] as Map<String, dynamic>?) ?? const {};
        _stats = SessionStats(
          fps: stats.fps,
          displayFps: Map.unmodifiable({
            for (final entry in displayFps.entries)
              int.parse(entry.key): (entry.value as num).toDouble(),
          }),
          displayFrameSizes: Map.unmodifiable({
            for (final entry in sizes.entries)
              if (entry.value case [final int width, final int height])
                int.parse(entry.key): ui.Size(width.toDouble(), height.toDouble()),
          }),
          bitrateKbps: stats.bitrateKbps,
          rttMs: stats.rttMs.round(),
          path: nativeLinkPath(stats.path) ?? _stats.path,
          directRoute: stats.path == null
              ? _stats.directRoute
              : nativeDirectRoute(stats.directRoute),
          bytesSent: stats.bytesSent ?? _stats.bytesSent,
          bytesReceived: stats.bytesReceived ?? _stats.bytesReceived,
          decodeMs: stats.decodeMs,
          codec: stats.codec,
        );
        _statistics.add(_stats);
        if (event.displays != null) _updateDisplays(event.displays!);
      case 'displays':
        _updateDisplays(event.displays!);
        if (event.text.isNotEmpty) {
          final metadata = jsonDecode(event.text) as Map<String, dynamic>;
          _setVirtualDisplayAvailable(metadata['can_add_virtual_display'] as bool? ?? false);
        }
      case 'display_textures':
        final metadata = jsonDecode(event.text) as Map<String, dynamic>;
        final minimum = _matchingWindow ? _matchGeneration : _matchSubscriptionGeneration;
        if (metadata['match_generation'] case final int generation when generation < minimum) {
          return;
        }
        _setDisplayTextures({
          for (final entry in (metadata['textures'] as Map<String, dynamic>).entries)
            int.parse(entry.key): entry.value as int,
        });
        _setDisplaySubscriptions((metadata['ids'] as List<dynamic>).cast<int>());
      case 'display_failed':
        final failure = jsonDecode(event.text) as Map<String, dynamic>;
        _displayFailures.add(DisplayStreamFailure(failure['id'] as int, failure['code'] as String));
      case 'display_recovered':
        final recovery = jsonDecode(event.text) as Map<String, dynamic>;
        _displayRecoveries.add(recovery['id'] as int);
      case 'match_window':
        final state = jsonDecode(event.text) as Map<String, dynamic>;
        _setMatchWindowState(
          MatchWindowState(
            supported: state['supported'] as bool,
            multiDisplay: state['multi_display'] as bool? ?? false,
            available: state['available'] as bool,
            display: nativeMatchedDisplay(state['display']),
            unavailableCode: state['unavailable_code'] as String?,
            failureCode: state['failure_code'] as String?,
            occupantParticipantId: state['occupant_participant_id'] as int?,
            takenOverByParticipantId: state['taken_over_by_participant_id'] as int?,
          ),
        );
      case 'app_view':
        _appView.receive(event.text);
        // The icon the number was on is gone with the application.
        if (_appView.state.multiSupported) {
          final ended = _appView.state.views.entries
              .where((entry) => entry.value.endReason != null)
              .map((entry) => entry.key);
          _appActivity.removeEnded(ended);
          appViewInput.removeEnded(ended);
        } else if (!_appView.state.active) {
          _appActivity.reset();
          appViewInput.reset();
        }
      case 'app_view_windows':
        _appWindows.receive(event.text);
        if (_appWindows.current case final snapshot?) {
          _setDisplaySubscriptions(snapshot.subscribedDisplayIds);
        }
      case 'app_view_notification':
        _appActivity.receiveNotification(event.text);
      case 'app_view_badge':
        _appActivity.receiveBadge(event.text);
      case 'app_view_caret':
        appViewInput.receiveCaret(event.text);
      case 'app_view_files':
        appViewInput.receiveFiles(event.text);
      case 'chat':
        _chat.receive(event.text);
      case 'jobs':
        _files.receive(event.text);
      case 'clipboard':
        _clipboard.receive(event.text, event.clipboardContent);
      case 'clipboard_state':
        _clipboard.receiveState(event.text);
      case 'permissions':
        if (!event.permissions.contains('input') && !_viewOnly) {
          _viewOnly = true;
          _viewOnlyEvents.add(true);
        }
      case 'cursor':
        unawaited(_updateCursor(event.text));
      case 'terminal':
        final j = jsonDecode(event.text) as Map<String, dynamic>;
        final handle = j['handle'] as String;
        final terminal = _terminals[handle];
        if (terminal != null) {
          terminal.receive(j);
        } else {
          (_earlyTerminal[handle] ??= []).add(j);
        }
      case 'forward':
        final j = jsonDecode(event.text) as Map<String, dynamic>;
        _forwards[j['handle']]?.receive(j['connections'] as int);
      case 'closed':
        if (_annotation.supported && !_annotation.closed) {
          _updateAnnotation(
            AnnotationState(supported: true, closed: true, revision: _annotation.revision + 1),
          );
        }
        final (:reason, :by) = nativeEndReason(event.text);
        _markClosed(reason, by: by);
    }
  }

  void _resetCursor() {
    _cursorGeneration++;
    _retireImage(_cursor.shape);
    _cursor = const RemoteCursor(visible: false);
    _cursorEvents.add(_cursor);
  }

  void _retireImage(ui.Image? image) {
    if (image == null) {
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) {
      SchedulerBinding.instance.addPostFrameCallback((_) => image.dispose());
      SchedulerBinding.instance.scheduleFrame();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  Future<void> _updateCursor(String payload) async {
    final j = jsonDecode(payload) as Map<String, dynamic>;
    if (j['kind'] == 'shape') {
      final generation = ++_cursorGeneration;
      final done = Completer<ui.Image>();
      final rgba = base64Decode(j['rgba'] as String);
      // The wire sends straight alpha. Flutter decodes premultiplied RGBA.
      for (var i = 0; i < rgba.length; i += 4) {
        final alpha = rgba[i + 3];
        for (var channel = i; channel < i + 3; channel++) {
          rgba[channel] = (rgba[channel] * alpha + 127) ~/ 255;
        }
      }
      ui.decodeImageFromPixels(
        rgba,
        j['width'] as int,
        j['height'] as int,
        ui.PixelFormat.rgba8888,
        done.complete,
      );
      final image = await done.future;
      if (_state.isClosed || generation != _cursorGeneration) {
        image.dispose();
        return;
      }
      final old = _cursor.shape;
      _cursor = RemoteCursor(
        shape: image,
        hotspot: ui.Offset(
          (j['hotspot_x'] as num).toDouble(),
          (j['hotspot_y'] as num).toDouble(),
        ),
        position: _cursor.position,
        displayId: _cursor.displayId,
        visible: _cursor.visible,
      );
      _retireImage(old);
    } else {
      _cursor = RemoteCursor(
        shape: _cursor.shape,
        hotspot: _cursor.hotspot,
        position: ui.Offset(
          (j['x'] as num?)?.toDouble() ?? _cursor.position.dx,
          (j['y'] as num?)?.toDouble() ?? _cursor.position.dy,
        ),
        displayId: j['display_id'] as int? ?? _cursor.displayId,
        visible: j['kind'] != 'hidden',
        movedExternally: cursorFollow && j['kind'] == 'position' && j['external_move'] == true,
      );
    }
    _cursorEvents.add(_cursor);
  }

  @override
  Future<RemoteTerminal> openTerminal({
    String shell = '',
    int rows = 24,
    int columns = 80,
  }) async {
    final id =
        (await _feature({
              'kind': 'terminal_open',
              'shell': shell,
              'rows': rows,
              'columns': columns,
            }))
            as String;
    final terminal = NativeTerminal(id, _feature);
    _terminals[id] = terminal;
    // The caller attaches its event listener before buffered PTY output is emitted.
    Timer.run(() {
      for (final event in _earlyTerminal.remove(id) ?? <Map<String, dynamic>>[]) {
        terminal.receive(event);
      }
    });
    return terminal;
  }

  @override
  Future<RemotePortForward> openPortForward({
    int localPort = 0,
    required String remoteHost,
    required int remotePort,
  }) async {
    final j =
        (await _feature({
              'kind': 'forward_open',
              'port': localPort,
              'host': remoteHost,
              'remote_port': remotePort,
            }))
            as Map<String, dynamic>;
    final id = j['id'] as String;
    return _forwards[id] = NativePortForward(id, j['address'] as String, _feature);
  }

  @override
  Future<RemotePortStatus> probePort({required String host, required int port}) async =>
      RemotePortStatus.values.byName(
        await _feature({'kind': 'forward_probe', 'host': host, 'remote_port': port}) as String,
      );

  void _disposeForwards() {
    for (final forward in _forwards.values) {
      forward.dispose();
    }
    _forwards.clear();
  }

  void _updateDisplays(List<rust.DisplayInfo> inventory) {
    final next = inventory.map(_display).toList(growable: false);
    if (next.length == _displays.length &&
        List.generate(next.length, (index) {
          final a = next[index], b = _displays[index];
          return a.id == b.id &&
              a.width == b.width &&
              a.height == b.height &&
              a.scale == b.scale &&
              a.primary == b.primary &&
              a.x == b.x &&
              a.y == b.y &&
              a.logicalX == b.logicalX &&
              a.logicalY == b.logicalY &&
              a.isVirtual == b.isVirtual &&
              a.kind == b.kind &&
              a.virtualOrdinal == b.virtualOrdinal &&
              a.name == b.name;
        }).every((same) => same)) {
      return;
    }
    _displays = next;
    if (windowsSessions.supported &&
        (_active != null && !_displays.any((display) => display.id == _active) ||
            _active == null && _displays.isNotEmpty)) {
      _active =
          _displays.where((display) => display.primary).firstOrNull?.id ??
          _displays.firstOrNull?.id;
      _activeEvents.add(_active);
    }
    _displayEvents.add(currentDisplays);
  }

  void _markClosed(String reason, {String? by}) {
    _updateCompanion(const {'available': false, 'enabled': false});
    _updateGameMode(null);
    if (_workspace?.currentTarget != null) _workspace?.update('null');
    _clipboard.reset();
    _assistanceState = const AssistanceState();
    _assistanceEvents.add(_assistanceState);
    _setRemoteInputSource(null);
    if (_matchWindowState.supported) _setMatchWindowState(const MatchWindowState());
    _appView.reset();
    _appWindows.reset();
    _appActivity.reset();
    _state = SessionState(SessionStateKind.closed, closeReason: reason, closedBy: by);
    _states.add(_state);
  }

  @override
  String get sessionId => _id;
  @override
  String get peerId => info.peerId;
  @override
  String get peerName => info.peerName;
  @override
  DevicePlatform get peerPlatform =>
      DevicePlatform.fromName(info.peerPlatform) ?? DevicePlatform.unknown;
  @override
  String get sas => info.sas;
  @override
  bool get passwordSaved => info.passwordSaved;
  @override
  Stream<SessionState> get state => _states.stream;
  @override
  SessionState get currentState => _state;
  @override
  Stream<SessionStats> get stats => _statistics.stream;
  @override
  SessionStats get currentStats => _stats;
  @override
  Stream<List<RemoteDisplay>> get displays => _displayEvents.stream;
  @override
  List<RemoteDisplay> get currentDisplays => List.unmodifiable(_displays);
  @override
  int? get activeDisplayId => _active;
  @override
  Stream<int?> get activeDisplayChanges => _activeEvents.stream;
  @override
  int? get textureId => _state.isClosed ? null : info.textureId;
  @override
  Stream<ui.Image>? get frames => null;
  @override
  ui.Image? get latestFrame => null;
  @override
  Stream<RemoteCursor> get cursor => _cursorEvents.stream;
  @override
  RemoteCursor get currentCursor => _cursor;
  @override
  Future<void> selectDisplay(int displayId) async {
    if (_matchingWindow) return;
    final generation = _matchGeneration;
    await command('display', text: '$displayId');
    if (!_matchingWindow && generation == _matchGeneration && !matchWindowState.enabled) {
      _setDisplaySubscriptions([displayId]);
    }
  }

  @override
  Future<void> subscribeDisplays(List<int> displayIds, {Set<int>? retainTextures}) async {
    if (_matchingWindow) return;
    final generation = _matchGeneration;
    final windowStreams = {
      for (final display in _displays)
        if (display.kind == RemoteDisplayKind.appViewWindow) display.id,
      for (final list in _appWindows.lists.values)
        for (final window in list.windows)
          if (window.isTopLevel && window.streamId != null) window.streamId!,
    };
    final windows = displayIds.where(windowStreams.contains).length;
    if (windows > 8 ||
        displayIds.length - windows > 4 ||
        displayIds.toSet().length != displayIds.length) {
      throw const KdError('invalid_argument', 'Select up to four distinct displays');
    }
    if (displayIds.any(
      (id) => !windowStreams.contains(id) && !_displays.any((display) => display.id == id),
    )) {
      throw const KdError(KdErrorCode.notFound, 'Unknown display');
    }
    if (!supportsMultipleDisplays) {
      if (displayIds.length == 1) return selectDisplay(displayIds.single);
      throw const KdError('unsupported', 'Multiple displays are unavailable');
    }
    await _feature({
      'kind': 'subscribe_displays',
      'ids': displayIds,
      if (retainTextures != null) 'retain_textures': retainTextures.toList(),
    });
    if (!_matchingWindow && generation == _matchGeneration && !matchWindowState.enabled) {
      _setDisplaySubscriptions(displayIds);
    }
  }

  @override
  Future<int> addVirtualDisplay({required int width, required int height}) async =>
      await _feature({'kind': 'add_virtual_display', 'width': width, 'height': height}) as int;

  @override
  Future<void> removeVirtualDisplay(int displayId) async {
    await _feature({'kind': 'remove_virtual_display', 'id': displayId});
  }

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) =>
      _matchedWindow('start_match_window', size);

  @override
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size) =>
      _matchedWindow('take_over_match_window', size);

  @override
  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size) =>
      _matchedWindow('resize_match_window', size);

  Future<MatchedDisplay> _matchedWindow(String kind, MatchWindowSize size) async =>
      (await _matchWindowCommand(kind, size))!;

  Future<MatchedDisplay?> _matchWindowCommand(String kind, [MatchWindowSize? size]) async {
    const closed = KdError('closed', 'The remote session has closed');
    if (_closing != null || _state.isClosed) throw closed;
    final generation = ++_matchGeneration;
    _matchingWindow = true;
    _translatedKeys.clear();
    _modifiers.clear();
    try {
      final result =
          await _feature({
                'kind': kind,
                'generation': generation,
                if (size != null)
                  'size': {
                    'width': size.width,
                    'height': size.height,
                    'hi_dpi': size.hiDpi,
                    'max_width': size.maxWidth,
                    'max_height': size.maxHeight,
                  },
              })
              as Map<String, dynamic>;
      if (_closing != null || _state.isClosed) throw closed;
      if (result['generation'] != generation) {
        throw const KdError('protocol', 'Unexpected window match generation');
      }
      if (generation == _matchGeneration) {
        _matchSubscriptionGeneration = generation;
        _setDisplaySubscriptions((result['display_ids'] as List).cast<int>());
      }
      if (result['error'] case final Map<String, dynamic> error) {
        throw KdError(error['code'] as String, error['message'] as String);
      }
      return nativeMatchedDisplay(result['display']);
    } finally {
      if (generation == _matchGeneration) _matchingWindow = false;
    }
  }

  @override
  Future<void> endMatchWindow() async {
    await _matchWindowCommand('end_match_window');
  }

  @override
  void sendMouseMoveToDisplay(int displayId, double x, double y) {
    if (_displayIds.contains(displayId)) _input('move', x: x, y: y, text: '$displayId');
  }

  @override
  Future<void> setQuality(QualityPreset preset) async {
    await command(
      'quality',
      text: preset.kind.name,
      x: (preset.fps ?? 0).toDouble(),
      y: (preset.kbps ?? 0).toDouble(),
    );
    _quality = preset;
  }

  @override
  QualityPreset get quality => _quality;
  @override
  Future<void> setViewOnly(bool viewOnly) async {
    await command('view_only', down: viewOnly);
    _viewOnly = viewOnly;
    _viewOnlyEvents.add(viewOnly);
  }

  @override
  bool get viewOnly => _viewOnly;
  @override
  Stream<bool> get viewOnlyChanges => _viewOnlyEvents.stream;
  @override
  KeyboardMode get keyboardMode => _keyboardMode;
  @override
  Future<void> setKeyboardMode(KeyboardMode mode) async {
    await releaseAllKeys();
    _keyboardMode = mode;
  }

  @override
  bool get macShortcutMapping => _macShortcutMapping;

  @override
  Future<void> setMacShortcutMapping(bool enabled) async {
    await command('mac_shortcut_mapping', down: enabled);
    _macShortcutMapping = enabled;
  }

  @override
  InputMethodMode get inputMethodMode => _inputMethodMode;

  @override
  Future<void> setInputMethodMode(InputMethodMode mode) async {
    await command('input_method_mode', down: mode == InputMethodMode.remote);
    _inputMethodMode = mode;
  }

  @override
  RemoteInputSource? get remoteInputSource => _remoteInputSource;

  @override
  Stream<RemoteInputSource?> get remoteInputSourceChanges => _inputSourceChanges.stream;

  void _setRemoteInputSource(RemoteInputSource? source) {
    if (source == _remoteInputSource) return;
    _remoteInputSource = source;
    _inputSourceChanges.add(source);
  }

  @override
  Future<void> switchRemoteInputSource() => command('switch_input_source');

  @override
  void sendMouseMove(double x, double y) {
    final inputId = _workspace?.currentTarget?.inputId;
    _input('move', x: x, y: y, text: inputId?.toString() ?? '');
  }

  @override
  void sendMouseButton(MouseButton button, bool down) =>
      _input('button', code: button.index, down: down);
  @override
  void sendMouseWheel(double dx, double dy, {bool pixels = true}) =>
      _input('wheel', x: dx, y: dy, down: pixels);
  @override
  void sendScroll(
    double dx,
    double dy, {
    ScrollPhase? phase,
    MomentumPhase? momentum,
  }) => _input(
    'wheel',
    x: dx,
    y: dy,
    down: true,
    // The protocol reserves enum value zero for an unspecified phase.
    scrollPhase: phase == null ? null : phase.index + 1,
    momentumPhase: momentum == null ? null : momentum.index + 1,
  );
  @override
  void sendKey(int hidUsage, bool down, {String? character}) {
    if (_matchingWindow || !_windowsDesktopReady) return;
    if (hidUsage >= 0x700e0 && hidUsage <= 0x700e7) {
      if (down) {
        _modifiers.add(hidUsage);
      } else {
        _modifiers.remove(hidUsage);
      }
    }
    if (!down && _translatedKeys.remove(hidUsage)) return;
    final shortcut = _modifiers.any(
      (usage) => !{0x700e1, 0x700e5}.contains(usage),
    );
    if (down &&
        _inputMethodMode == InputMethodMode.local &&
        _keyboardMode == KeyboardMode.translate &&
        !shortcut &&
        character != null &&
        character.isNotEmpty) {
      _translatedKeys.add(hidUsage);
      sendText(character);
      return;
    }
    if (down) _translatedKeys.remove(hidUsage);
    _input('key', code: hidUsage, down: down);
  }

  @override
  void sendText(String text) {
    if (_inputMethodMode == InputMethodMode.local) _input('text', text: text);
  }

  @override
  Future<void> sendCtrlAltDel() async => unsupported('secure attention sequence');
  @override
  Future<void> releaseAllKeys() async {
    _translatedKeys.clear();
    _modifiers.clear();
    if (_closing != null || _state.isClosed || !_windowsDesktopReady) return;
    try {
      await command('release');
    } on KdError catch (error) {
      // Focus changes can race with native teardown, which already releases input.
      if (_closing == null &&
          !_state.isClosed &&
          error.code != 'closed' &&
          !(error.code == 'unavailable' && windowsSessions.supported)) {
        rethrow;
      }
    }
  }

  @override
  ClipboardSync get clipboard => _clipboard;
  @override
  Future<void> syncClipboardFromOtherSession() => _clipboard.syncFromOtherSession();
  @override
  FileTransfer get files => _files;
  @override
  Chat get chat => _chat;

  @override
  AssistanceState get assistanceState => _assistanceState;
  @override
  Stream<AssistanceState> get assistanceChanges => _assistanceEvents.stream;
  @override
  Set<SessionPermission> get grantedPermissions => Set.unmodifiable(_grants);
  @override
  Stream<Set<SessionPermission>> get permissionChanges => _permissionEvents.stream;

  Future<void> _assist(Map<String, Object?> request) {
    if (_state.isClosed) {
      return Future.error(
        const KdError('closed', 'The remote session has closed'),
      );
    }
    return nativeCall(
      () => _assistanceCall(sessionId: sessionId, payload: jsonEncode(request)),
    );
  }

  @override
  Future<void> setAudio({required bool enabled, double? volume}) =>
      _assist({'kind': 'audio', 'enabled': enabled, 'volume': volume});
  @override
  Future<void> setPrivacy({
    required bool enabled,
    bool blockLocalInput = false,
  }) => _assist({
    'kind': 'privacy',
    'enabled': enabled,
    'block_input': blockLocalInput,
  });
  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) =>
      _assist({'kind': action.name, 'reconnect': reconnect});
  @override
  Future<void> startRecording(String path) => _assist({'kind': 'recording_start', 'path': path});
  @override
  Future<void> stopRecording() => _assist({'kind': 'recording_stop'});

  @override
  Future<void> close() => _closing ??= () async {
    if (_state.isClosed) return;
    try {
      await command('close');
    } finally {
      if (!_state.isClosed) _markClosed('local');
    }
  }();

  Future<void> disposeStreams() async {
    _gameMode.dispose();
    appViewInput.dispose();
    for (final terminal in _terminals.values) {
      terminal.dispose();
    }
    _disposeForwards();
    _cursorGeneration++;
    _retireImage(_cursor.shape);
    await Future.wait([
      _companionChanges.close(),
      _cursorEvents.close(),
      _files.dispose(),
      _clipboard.dispose(),
      _states.close(),
      _statistics.close(),
      _displayEvents.close(),
      _framePresentationEvents.close(),
      _displaySubscriptions.close(),
      _displayTextureEvents.close(),
      _displayFailures.close(),
      _displayRecoveries.close(),
      _virtualDisplayAvailability.close(),
      _matchWindowEvents.close(),
      _appView.dispose(),
      _appWindows.dispose(),
      _appStageFrameEvents.close(),
      _appActivity.dispose(),
      _activeEvents.close(),
      _viewOnlyEvents.close(),
      _assistanceEvents.close(),
      _annotationEvents.close(),
      _sharedAnnotations.dispose(),
      _groupChat.dispose(),
      _collaboration.dispose(),
      _elevation.changes.close(),
      _windowsSessionChanges.close(),
      _permissionEvents.close(),
      _chat.dispose(),
      _linkChanges.close(),
      _inputChanges.close(),
      _macosScreenLockChanges.close(),
      _inputSourceChanges.close(),
      if (_workspace case final workspace?) workspace.dispose(),
    ]);
  }
}
