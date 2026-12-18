import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Display, FlutterView, PlatformDispatcher, Size;

import '../api/cast.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../api/models.dart';
import '../api/second_screen.dart';
import '../cast_state.dart';
import '../second_screen_state.dart';
import 'generated/api.dart' as rust;
import 'native_cast.dart';
import 'native_session.dart';
import 'native_virtual_display_driver.dart';

Future<dynamic> callSecondScreen(String action, [Map<String, Object?> args = const {}]) async =>
    jsonDecode(
      await nativeCall(
        () => rust.clientAssistance(
          payload: jsonEncode({
            'kind': 'second_screen',
            'second_screen': {'action': action, ...args},
          }),
        ),
      ),
    );

/// The first of [views] (all views by default) and its display, preferring one that is on
/// a display: a macOS window that is not on screen has none, and asking for it throws.
(FlutterView, Display?)? viewWithDisplay([Iterable<FlutterView>? views]) {
  FlutterView? first;
  for (final view in views ?? PlatformDispatcher.instance.views) {
    first ??= view;
    try {
      return (view, view.display);
    } on Object {
      continue;
    }
  }
  return first == null ? null : (first, null);
}

CastScreen? secondScreenMetrics([FlutterView? view]) {
  final mobile = Platform.isAndroid || Platform.isIOS;
  final found = viewWithDisplay(view == null ? null : [view]);
  if (found == null) return null;
  final (window, display) = found;
  // Without a display a desktop lets the native side measure its screen.
  if (display == null && !mobile) return null;
  final size = mobile
      ? Size(
          window.physicalSize.width - window.padding.left - window.padding.right,
          window.physicalSize.height - window.padding.top - window.padding.bottom,
        )
      : display!.size;
  final scale = mobile ? window.devicePixelRatio : display!.devicePixelRatio;
  if (size.isEmpty || !size.isFinite || !scale.isFinite) return null;
  final refresh = display?.refreshRate ?? 0;
  return CastScreen(
    pixelWidth: size.width.round(),
    pixelHeight: size.height.round(),
    scale: scale,
    refreshHz: refresh.isFinite ? refresh : 0,
    platform: Platform.operatingSystem,
    touch: mobile,
  );
}

Map<String, Object>? _screen(CastScreen? screen) => screen == null
    ? null
    : {
        'pixel_width': screen.pixelWidth,
        'pixel_height': screen.pixelHeight,
        'scale': screen.scale,
        'refresh_hz': screen.refreshHz,
        'touch': screen.touch,
      };

class NativeSecondScreen extends SecondScreenApi {
  late final driver = NativeVirtualDisplayDriver(callSecondScreen, refreshSupport);
  final _supportChanges = StreamController<SecondScreenHostSupport>.broadcast();
  final _sessionChanges = StreamController<List<SecondScreenSession>>.broadcast();
  final _active = <String, SecondScreenState>{};
  final _pending = <String, SecondScreenState>{};
  final _ended = <String, SecondScreenState>{};
  final _requests = <String, ConnectRequest>{};
  SecondScreenHostSupport _support = const SecondScreenHostSupport(supported: false);
  int _sequence = 0;
  Timer? _poll;
  bool _disposed = false;

  void start() {
    if (_poll != null || _disposed) return;
    void refresh() {
      unawaited(refreshSupport());
      if (Platform.isWindows) unawaited(driver.refresh());
    }

    refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  Future<void> refreshSupport() async {
    try {
      final data = await callSecondScreen('support') as Map<String, dynamic>;
      if (_disposed) return;
      final support = SecondScreenHostSupport(
        supported: data['supported'] == true,
        reason: data['reason'] as String?,
      );
      if (_support.supported == support.supported && _support.reason == support.reason) return;
      _support = support;
      _supportChanges.add(support);
    } on KdError {
      // The client may still be initializing or changing its local host configuration.
    }
  }

  @override
  SecondScreenHostSupport get hostSupport => _support;

  @override
  Stream<SecondScreenHostSupport> get hostSupportChanges =>
      castSnapshots(() => _support, _supportChanges.stream);

  List<SecondScreenSession> _snapshots() => List.unmodifiable(
    [..._pending.values, ..._active.values].map((state) => state.snapshot()),
  );

  @override
  Stream<List<SecondScreenSession>> get sessions =>
      castSnapshots(_snapshots, _sessionChanges.stream);

  @override
  Future<SecondScreenSide> preferredSide(String fingerprint) async =>
      SecondScreenSide.values.byName(
        await callSecondScreen('preferred_side', {'fingerprint': fingerprint}) as String,
      );

  @override
  ClientAttempt<SecondScreenSession> useAsSecondScreen(
    CastTarget target, {
    SecondScreenSide? side,
    String? code,
  }) => _attempt(
    SecondScreenRole.host,
    target.id,
    target.name,
    side,
    'start',
    {'target': nativeCastTarget(target), 'code': code},
  );

  @override
  ClientAttempt<SecondScreenSession> becomeSecondScreen(
    ConnectRequest request, {
    SecondScreenSide? side,
  }) => _attempt(
    SecondScreenRole.display,
    request.peerId,
    request.peerId,
    side,
    'become',
    {
      'peer': request.peerId,
      'password': request.password,
      'path': request.path.name,
      'remember_password': request.rememberPassword,
      'accept_new_key': request.acceptNewPeerKey,
      'connect_code': request.connectCode,
      'screen': _screen(secondScreenMetrics()),
    },
    request: request,
  );

  ClientAttempt<SecondScreenSession> _attempt(
    SecondScreenRole role,
    String peer,
    String name,
    SecondScreenSide? side,
    String action,
    Map<String, Object?> args, {
    ConnectRequest? request,
  }) {
    final id = 'second-screen-${++_sequence}';
    var cancelled = false;
    String? sessionId;
    Future<void> cancel() async {
      cancelled = true;
      await callSecondScreen('stop', {'id': sessionId ?? id});
    }

    final pending = SecondScreenState(
      id: id,
      role: role,
      peerId: peer,
      peerName: name,
      side: side ?? SecondScreenSide.right,
      setSide: (_) async => throw const KdError(KdErrorCode.secondScreenRejected),
      stop: cancel,
    );
    if (request != null) _requests[id] = request;
    _pending[id] = pending;
    _publish();
    request?.onStage?.call(SessionStateKind.connecting);
    final result = () async {
      try {
        final data =
            await callSecondScreen(action, {'id': id, 'side': side?.name, ...args})
                as Map<String, dynamic>;
        sessionId = data['id'] as String;
        if (cancelled) {
          await callSecondScreen('stop', {'id': sessionId});
          throw const KdError(KdErrorCode.cancelled);
        }
        final state = receive(data);
        if (role == SecondScreenRole.display && state.viewer == null) {
          await sessions
              .firstWhere(
                (views) => views.any((view) => view.id == sessionId && view.session != null),
              )
              .timeout(
                const Duration(seconds: 5),
                onTimeout: () {
                  throw const KdError(
                    KdErrorCode.secondScreenRejected,
                    'The display viewer did not start',
                  );
                },
              );
        }
        if (cancelled || state.phase == SecondScreenPhase.ended) {
          throw const KdError(KdErrorCode.cancelled);
        }
        request?.onStage?.call(SessionStateKind.connected);
        return state.snapshot();
      } on KdError catch (error) {
        pending.transition(SecondScreenPhase.ended, reason: error.code);
        rethrow;
      } finally {
        _requests.remove(id);
        _pending.remove(id)?.transition(SecondScreenPhase.ended);
        _publish();
      }
    }();
    return ClientAttempt(result, cancel);
  }

  void stage(String id, SessionStateKind stage, [String sas = '']) {
    final pending = _pending[id];
    if (pending == null) return;
    final request = _requests[id];
    request?.onStage?.call(stage);
    if (sas.isNotEmpty) {
      pending.approvalSas = sas;
      request?.onSas?.call(sas);
    }
    if (stage == SessionStateKind.waitingApproval) {
      pending.transition(SecondScreenPhase.waitingApproval);
      _publish();
    }
  }

  SecondScreenState receive(Map<String, dynamic> data, [NativeRemoteSession? viewer]) {
    final id = data['id'] as String;
    if (_ended[id] case final ended?) return ended;
    final role = SecondScreenRole.values.byName(data['role'] as String);
    final phase = SecondScreenPhase.values.byName(data['phase'] as String);
    final state = _active.putIfAbsent(
      id,
      () => SecondScreenState(
        id: id,
        role: role,
        peerId: data['peer_id'] as String,
        peerName: data['peer_name'] as String,
        side: SecondScreenSide.values.byName(data['side'] as String),
        setSide: (side) async {
          if (role != SecondScreenRole.host) {
            throw const KdError(KdErrorCode.secondScreenRejected);
          }
          receive(
            await callSecondScreen('side', {'id': id, 'side': side.name}) as Map<String, dynamic>,
          );
        },
        stop: () async => callSecondScreen('stop', {'id': id}),
        updateScreen: (screen, center) async => callSecondScreen(
          'screen',
          {
            'id': id,
            'screen': _screen(screen),
            'center': center == null ? null : [center.x, center.y],
          },
        ),
        pinWindow: (title) async => callSecondScreen('pin', {'id': id, 'title': title}),
        unpinWindow: () async => callSecondScreen('unpin', {'id': id}),
      ),
    );
    state
      ..side = SecondScreenSide.values.byName(data['side'] as String)
      ..width = data['pixel_width'] as int
      ..height = data['pixel_height'] as int
      ..scale = (data['scale'] as num).toDouble()
      ..refreshHz = switch (data['refresh_hz']) {
        final int rate when rate > 0 => rate,
        _ => null,
      }
      ..physicalDisplay = data['physical_display'] as int?;
    if (viewer != null) state.viewer = viewer;
    if (phase != SecondScreenPhase.connecting || state.phase == SecondScreenPhase.connecting) {
      state.transition(phase, reason: data['end_reason'] as String?);
    }
    if (phase == SecondScreenPhase.ended) {
      _active.remove(id);
      _ended[id] = state;
      if (_ended.length > 32) _ended.remove(_ended.keys.first);
    }
    _publish(phase == SecondScreenPhase.ended ? state.snapshot() : null);
    return state;
  }

  void _publish([SecondScreenSession? ended]) {
    if (_disposed) return;
    final current = _snapshots();
    if (ended != null) _sessionChanges.add(List.unmodifiable([...current, ended]));
    _sessionChanges.add(current);
  }

  Future<void> dispose() async {
    _disposed = true;
    _poll?.cancel();
    await driver.dispose();
    for (final state in [..._pending.values, ..._active.values]) {
      state.transition(SecondScreenPhase.ended);
    }
    _active.clear();
    _ended.clear();
    _pending.clear();
    _requests.clear();
    await _supportChanges.close();
    await _sessionChanges.close();
  }
}
