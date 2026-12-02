import 'dart:async';

import '../api/camera.dart';
import '../api/errors.dart';

const _devices = [
  CameraDevice(id: 1, name: 'Synthetic camera 1', resolutions: [CameraResolution(320, 240)]),
  CameraDevice(id: 2, name: 'Synthetic camera 2', resolutions: [CameraResolution(640, 360)]),
];

class MockCamera implements CameraClient {
  MockCamera(this.exists, this.unattended, this.grant);
  final bool Function(String, bool) exists;
  final bool Function(String) unattended;
  final void Function(String, bool, bool) grant;
  final _sessions = <(bool, String), MockCameraSession>{};
  final _incoming = StreamController<IncomingCameraRequest>.broadcast();
  CameraFailure? failure;

  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => _incoming.stream;

  @override
  MockCameraSession sessionCamera(String sessionId, {bool hosted = false}) => _sessions.putIfAbsent(
    (hosted, sessionId),
    () => MockCameraSession(this, sessionId, hosted),
  );

  void revoked(String id, {required bool hosted}) => _sessions[(hosted, id)]?.revoke();

  void ended(String id, {required bool hosted}) {
    final session = _sessions.remove((hosted, id));
    if (session != null) unawaited(session.dispose());
  }

  Future<void> dispose() async {
    for (final (hosted, id) in _sessions.keys.toList()) {
      ended(id, hosted: hosted);
    }
    await _incoming.close();
  }
}

class MockCameraSession implements CameraSession {
  MockCameraSession(this._owner, this._id, this._hosted);
  final MockCamera _owner;
  final String _id;
  final bool _hosted;
  final _changes = StreamController<CameraViewState?>.broadcast();
  CameraViewState _state = const CameraViewState();
  bool _manualOnly = false;
  int _next = 0;

  bool get _exists => !_changes.isClosed && _owner.exists(_id, _hosted);

  @override
  CameraViewState? get state => _exists ? _state : null;
  @override
  Stream<CameraViewState?> get changes => _changes.stream;
  @override
  Future<CameraViewState?> refresh() async => state;

  Never _fail(CameraFailure failure) => throw KdError(failure.code, failure.name);

  void _publish(CameraViewState next) {
    final wasViewing = _state.phase == CameraPhase.viewing;
    _state = next;
    final viewing = next.phase == CameraPhase.viewing;
    if (viewing != wasViewing) _owner.grant(_id, _hosted, viewing);
    _changes.add(next);
  }

  @override
  Future<List<CameraDevice>> listCameras() async {
    if (_hosted || !_exists) _fail(CameraFailure.unavailable);
    if (_owner.failure == CameraFailure.policyDisabled) _fail(CameraFailure.policyDisabled);
    return _devices;
  }

  int _start(int deviceId) {
    if (!_exists) _fail(CameraFailure.unavailable);
    if (_state.phase != CameraPhase.idle) _fail(CameraFailure.busy);
    final id = ++_next;
    if (_owner.failure == CameraFailure.policyDisabled) {
      _publish(CameraViewState(id: id, deviceId: deviceId, failure: CameraFailure.policyDisabled));
      return id;
    }
    _publish(CameraViewState(id: id, deviceId: deviceId, phase: CameraPhase.awaitingConsent));
    if (_hosted) {
      if (!_manualOnly && _owner.unattended(_id)) {
        _answer(id, true);
      } else {
        _owner._incoming.add(
          IncomingCameraRequest(sessionId: _id, requestId: id, deviceId: deviceId),
        );
      }
    }
    return id;
  }

  int simulateIncoming(int deviceId) => _start(deviceId);
  void simulatePeerAnswer(bool allow) => _answer(_state.id, allow);

  @override
  Future<void> open(int deviceId) async {
    if (_hosted) _fail(CameraFailure.unavailable);
    _start(deviceId);
  }

  @override
  Future<void> switchCamera(int deviceId) async {
    if (_hosted) _fail(CameraFailure.unavailable);
    await close();
    _start(deviceId);
  }

  @override
  Future<void> answer(int requestId, {required bool allow}) async {
    if (!_hosted) _fail(CameraFailure.unavailable);
    _answer(requestId, allow);
  }

  void _answer(int requestId, bool allow) {
    if (!_exists || _state.id != requestId || _state.phase != CameraPhase.awaitingConsent) {
      _fail(CameraFailure.unavailable);
    }
    final device = _devices.where((device) => device.id == _state.deviceId).firstOrNull;
    final failure = !allow
        ? CameraFailure.denied
        : _owner.failure ?? (device == null ? CameraFailure.notFound : null);
    if (failure != null) {
      _finish(failure);
      return;
    }
    final resolution = device!.resolutions.first;
    _publish(
      CameraViewState(
        id: requestId,
        deviceId: _state.deviceId,
        phase: CameraPhase.viewing,
        width: resolution.width,
        height: resolution.height,
      ),
    );
  }

  void _finish(CameraFailure? error) {
    if (_state.phase == CameraPhase.idle) return;
    _publish(CameraViewState(id: _state.id, deviceId: _state.deviceId, failure: error));
  }

  void revoke() {
    if (_hosted && _state.phase != CameraPhase.idle) _manualOnly = true;
    _finish(CameraFailure.revoked);
  }

  @override
  Future<void> close() async {
    if (!_exists) _fail(CameraFailure.unavailable);
    if (_hosted) {
      revoke();
    } else {
      _finish(null);
    }
  }

  Future<void> dispose() async {
    _finish(CameraFailure.unavailable);
    await _changes.close();
  }
}
