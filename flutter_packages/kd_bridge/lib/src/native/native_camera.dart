import 'dart:async';
import 'dart:convert';

import '../api/camera.dart';
import '../api/errors.dart';

class NativeCamera implements CameraClient {
  NativeCamera(this._call);
  final Future<String> Function(String) _call;
  final _sessions = <(bool, String), _NativeCameraSession>{};
  final _requests = StreamController<IncomingCameraRequest>.broadcast();

  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => _requests.stream;

  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      _session(sessionId, hosted);

  _NativeCameraSession _session(String id, bool hosted) =>
      _sessions.putIfAbsent((hosted, id), () => _NativeCameraSession(_call, id, hosted));

  void receive(String id, {required bool hosted, required String json}) {
    final session = _session(id, hosted);
    final previous = session.state;
    final current = _state(jsonDecode(json));
    session.update(current);
    if (hosted &&
        current?.phase == CameraPhase.awaitingConsent &&
        (previous?.phase != current!.phase || previous?.id != current.id)) {
      _requests.add(
        IncomingCameraRequest(
          sessionId: id,
          requestId: current.id,
          deviceId: current.deviceId,
        ),
      );
    }
  }

  void ended(String id, {required bool hosted}) {
    final session = _sessions.remove((hosted, id));
    if (session == null) return;
    final state = session.state;
    if (state != null && state.phase != CameraPhase.idle) {
      session.update(
        CameraViewState(id: state.id, deviceId: state.deviceId, failure: CameraFailure.unavailable),
      );
    }
    unawaited(session.dispose());
  }

  void resetHosted() {
    for (final (hosted, id) in _sessions.keys.toList()) {
      if (hosted) ended(id, hosted: true);
    }
  }

  Future<void> dispose() async {
    for (final (hosted, id) in _sessions.keys.toList()) {
      ended(id, hosted: hosted);
    }
    await _requests.close();
  }
}

class _NativeCameraSession implements CameraSession {
  _NativeCameraSession(this._call, this._id, this._hosted);
  final Future<String> Function(String) _call;
  final String _id;
  final bool _hosted;
  final _changes = StreamController<CameraViewState?>.broadcast();
  CameraViewState? _current;
  int _revision = 0;

  @override
  CameraViewState? get state => _current;
  @override
  Stream<CameraViewState?> get changes => _changes.stream;

  void update(CameraViewState? state) {
    if (_changes.isClosed) return;
    _revision++;
    _current = state;
    _changes.add(state);
  }

  Future<void> dispose() => _changes.close();

  Future<Object?> _request(String action, {int? device, int? id, bool? allow}) async {
    if (_changes.isClosed) throw const KdError('closed', 'Session ended');
    return jsonDecode(
      await _call(
        jsonEncode({
          'kind': 'camera',
          'session_id': _id,
          'hosted': _hosted,
          'camera': {'action': action, 'device_id': ?device, 'id': ?id, 'allow': ?allow},
        }),
      ),
    );
  }

  @override
  Future<CameraViewState?> refresh() async {
    final revision = _revision;
    final prior = state;
    final next = _state(await _request('state'));
    if (_revision == revision) {
      // The frame event owns texture metadata, while State is also used by the host panel.
      if (prior?.phase != CameraPhase.viewing ||
          next?.phase != CameraPhase.viewing ||
          prior?.id != next?.id ||
          prior?.textureId == null) {
        update(next);
      }
    }
    return state;
  }

  @override
  Future<List<CameraDevice>> listCameras() async {
    final devices = await _request('list') as List<dynamic>;
    return List.unmodifiable(
      devices.cast<Map<String, dynamic>>().map(
        (device) => CameraDevice(
          id: device['id'] as int,
          name: device['name'] as String,
          resolutions: List.unmodifiable(
            (device['resolutions'] as List<dynamic>).cast<Map<String, dynamic>>().map(
              (size) => CameraResolution(size['width'] as int, size['height'] as int),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Future<void> open(int deviceId) async {
    await _request('open', device: deviceId);
  }

  @override
  Future<void> switchCamera(int deviceId) async {
    await _request('switch', device: deviceId);
  }

  @override
  Future<void> close() async {
    await _request('close');
  }

  @override
  Future<void> answer(int requestId, {required bool allow}) async {
    await _request('answer', id: requestId, allow: allow);
  }
}

CameraViewState? _state(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  final phase = value['phase'] as String;
  return CameraViewState(
    id: value['id'] as int,
    deviceId: value['device_id'] as int,
    phase: phase == 'awaiting_consent'
        ? CameraPhase.awaitingConsent
        : CameraPhase.values.byName(phase),
    failure: CameraFailure.values
        .where((failure) => failure.code == 'camera_${value['error']}')
        .firstOrNull,
    textureId: value['texture_id'] as int?,
    width: value['width'] as int?,
    height: value['height'] as int?,
  );
}
