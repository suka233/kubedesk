import 'dart:async';

import '../api/assistance.dart';
import '../api/cast.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../api/models.dart';
import '../api/second_screen.dart';
import '../cast_state.dart';
import '../second_screen_state.dart';
import 'mock_options.dart';
import 'mock_session.dart';

/// Deterministic second-screen scenarios for the nearby-device and viewer interfaces.
class MockSecondScreen extends SecondScreenApi {
  MockSecondScreen(this.options)
    : _support = SecondScreenHostSupport(
        supported:
            options.platform == DevicePlatform.macos || options.platform == DevicePlatform.windows,
        reason:
            options.platform == DevicePlatform.macos || options.platform == DevicePlatform.windows
            ? null
            : 'unsupportedPlatform',
      );

  final MockOptions options;
  final _changes = StreamController<List<SecondScreenSession>>.broadcast();
  final _supportChanges = StreamController<SecondScreenHostSupport>.broadcast();
  final _active = <String, SecondScreenState>{};
  final _preferences = <String, SecondScreenSide>{};
  SecondScreenHostSupport _support;
  String? _nextError;
  int _sequence = 0;

  /// The screen the pretend device reports when this computer makes it a second screen, in
  /// physical pixels. A demonstration sets it to the size of the device it draws.
  ({int width, int height, double scale, int refreshHz}) hostScreen = (
    width: 1920,
    height: 1080,
    scale: 2,
    refreshHz: 60,
  );

  @override
  SecondScreenHostSupport get hostSupport => _support;
  @override
  Stream<SecondScreenHostSupport> get hostSupportChanges =>
      castSnapshots(() => _support, _supportChanges.stream);
  @override
  Stream<List<SecondScreenSession>> get sessions => castSnapshots(_snapshots, _changes.stream);

  List<SecondScreenSession> _snapshots() =>
      List.unmodifiable(_active.values.map((state) => state.snapshot()));

  void _publish([SecondScreenSession? ended]) {
    final current = _snapshots();
    if (ended != null) _changes.add(List.unmodifiable([...current, ended]));
    _changes.add(current);
  }

  void simulateHostSupport(String? reason) {
    _support = SecondScreenHostSupport(supported: reason == null, reason: reason);
    _supportChanges.add(_support);
  }

  void rejectNext(String code) => _nextError = code;

  /// Remembers that the device with [fingerprint] was last placed on [side].
  void simulatePreferredSide(String fingerprint, SecondScreenSide side) =>
      _preferences[fingerprint] = side;

  @override
  Future<SecondScreenSide> preferredSide(String fingerprint) async =>
      _preferences[fingerprint] ?? SecondScreenSide.right;

  @override
  ClientAttempt<SecondScreenSession> useAsSecondScreen(
    CastTarget target, {
    SecondScreenSide? side,
    String? code,
  }) => _start(
    SecondScreenRole.host,
    target.id,
    target.name,
    side ?? _preferences[target.id] ?? SecondScreenSide.right,
    !target.trusted && code == null,
  );

  @override
  ClientAttempt<SecondScreenSession> becomeSecondScreen(
    ConnectRequest request, {
    SecondScreenSide? side,
  }) => _start(
    SecondScreenRole.display,
    request.peerId,
    request.peerId,
    side ?? _preferences[request.peerId] ?? SecondScreenSide.right,
    true,
    request: request,
  );

  Future<SecondScreenSession> startCompanion(
    String peerId,
    String peerName,
    SecondScreenSide? side,
  ) => _start(
    SecondScreenRole.host,
    peerId,
    peerName,
    side ?? _preferences[peerId] ?? SecondScreenSide.right,
    false,
  ).result;

  ClientAttempt<SecondScreenSession> _start(
    SecondScreenRole role,
    String peer,
    String name,
    SecondScreenSide side,
    bool approval, {
    ConnectRequest? request,
  }) {
    final sequence = ++_sequence;
    final id = 'mock-second-screen-$sequence';
    late final SecondScreenState state;

    Future<void> stop() async {
      if (!_active.containsKey(id)) return;
      state.transition(SecondScreenPhase.ended, reason: 'local');
      _active.remove(id);
      await state.viewer?.close();
      _publish(state.snapshot());
    }

    state = SecondScreenState(
      id: id,
      role: role,
      peerId: peer,
      peerName: name,
      side: side,
      setSide: (side) async {
        if (role != SecondScreenRole.host || !_active.containsKey(id)) {
          throw const KdError(KdErrorCode.secondScreenRejected);
        }
        state.side = side;
        _preferences[peer] = side;
        _publish();
      },
      stop: stop,
      updateScreen: (screen, _) async {
        if (screen != null && role == SecondScreenRole.display && _active.containsKey(id)) {
          state
            ..width = screen.pixelWidth
            ..height = screen.pixelHeight
            ..scale = screen.scale
            ..refreshHz = screen.refreshHz >= 144
                ? 144
                : screen.refreshHz >= 120
                ? 120
                : 60;
          _publish();
        }
      },
    );
    _active[id] = state;
    _publish();
    request?.onStage?.call(SessionStateKind.connecting);
    final result = () async {
      final nextError = _nextError;
      _nextError = null;
      try {
        if (role == SecondScreenRole.host && !_support.supported) {
          throw KdError(switch (_support.reason) {
            'noDriver' => KdErrorCode.secondScreenNoDriver,
            'disabledInSettings' => KdErrorCode.secondScreenDisabled,
            'policyDenied' => KdErrorCode.secondScreenPolicyDenied,
            _ => KdErrorCode.secondScreenUnsupported,
          });
        }
        await mockWait(options.stepDelay);
        if (!_active.containsKey(id)) throw const KdError(KdErrorCode.cancelled);
        if (approval) {
          final sas = '${100000 + sequence % 900000}';
          state.approvalSas = sas;
          request?.onStage?.call(SessionStateKind.waitingApproval);
          request?.onSas?.call(sas);
          state.transition(SecondScreenPhase.waitingApproval);
          _publish();
          await mockWait(options.stepDelay);
        }
        if (!_active.containsKey(id)) throw const KdError(KdErrorCode.cancelled);
        if (nextError != null) throw KdError(nextError);
        if (role == SecondScreenRole.display) {
          final viewer = MockRemoteSession(
            options: options,
            sessionId: id,
            peerId: peer,
            peerName: name,
            peerPlatform: DevicePlatform.windows,
            supportsPen: true,
          );
          viewer.simulatePermissions({SessionPermission.view, SessionPermission.input});
          state.viewer = viewer;
          unawaited(viewer.state.firstWhere((state) => state.isClosed).then((_) => stop()));
        }
        state
          ..width = hostScreen.width
          ..height = hostScreen.height
          ..scale = hostScreen.scale
          ..refreshHz = hostScreen.refreshHz
          ..transition(SecondScreenPhase.live);
        _preferences[peer] = side;
        request?.onStage?.call(SessionStateKind.connected);
        _publish();
        return state.snapshot();
      } on KdError catch (error) {
        state.transition(SecondScreenPhase.ended, reason: error.code);
        _active.remove(id);
        _publish(state.snapshot());
        rethrow;
      }
    }();
    return ClientAttempt(result, stop);
  }

  /// Simulates a short outage without discarding the session or its placement.
  Future<void> simulateReconnect(String id) async {
    final state = _active[id];
    if (state == null || state.phase != SecondScreenPhase.live) return;
    state.transition(SecondScreenPhase.reconnecting);
    _publish();
    await mockWait(options.stepDelay);
    if (_active.containsKey(id)) {
      state.transition(SecondScreenPhase.live);
      _publish();
    }
  }

  Future<void> dispose() async {
    for (final state in _active.values.toList()) {
      await state.stop();
    }
    await _changes.close();
    await _supportChanges.close();
  }
}
