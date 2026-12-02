import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';

const cameraDevices = [
  CameraDevice(
    id: 1,
    name: 'FaceTime HD Camera',
    resolutions: [CameraResolution(640, 480), CameraResolution(1280, 720)],
  ),
  CameraDevice(id: 2, name: 'USB Webcam', resolutions: [CameraResolution(1920, 1080)]),
];

/// The camera of one session whose states the test gives by hand, and that
/// records what the interface asks of it.
class FakeCameraSession implements CameraSession {
  FakeCameraSession([this._state = const CameraViewState()]);

  CameraViewState? _state;
  final _changes = StreamController<CameraViewState?>.broadcast();

  /// What was asked, in order: `list`, `open 1`, `switch 2`, `close`,
  /// `answer 3 true`.
  final List<String> log = [];

  /// What the next listing returns, or fails with.
  List<CameraDevice> devices = cameraDevices;
  Object? listError;
  Completer<void>? listGate;
  Object? openError;
  int _next = 0;

  @override
  CameraViewState? get state => _state;

  @override
  Stream<CameraViewState?> get changes => _changes.stream;

  void emit(CameraViewState? state) {
    _state = state;
    _changes.add(state);
  }

  /// A request is out for [device].
  void awaiting([int device = 1, int? id]) => emit(
    CameraViewState(id: id ?? _next, deviceId: device, phase: CameraPhase.awaitingConsent),
  );

  void starting([int device = 1]) =>
      emit(CameraViewState(id: _next, deviceId: device, phase: CameraPhase.starting));

  void viewing({int device = 1, int? texture = 7, int width = 1280, int height = 720}) => emit(
    CameraViewState(
      id: _next,
      deviceId: device,
      phase: CameraPhase.viewing,
      textureId: texture,
      width: width,
      height: height,
    ),
  );

  /// The request or picture ended, because of [failure] or on purpose (null).
  void ended([CameraFailure? failure, int device = 1]) =>
      emit(CameraViewState(id: _next, deviceId: device, failure: failure));

  void end() => unawaited(_changes.close());

  @override
  Future<CameraViewState?> refresh() async => _state;

  @override
  Future<List<CameraDevice>> listCameras() async {
    log.add('list');
    await listGate?.future;
    final error = listError;
    if (error != null) throw error;
    return devices;
  }

  @override
  Future<void> open(int deviceId) async {
    log.add('open $deviceId');
    final error = openError;
    if (error != null) {
      openError = null;
      throw error;
    }
    _next++;
    awaiting(deviceId);
  }

  @override
  Future<void> switchCamera(int deviceId) async {
    log.add('switch $deviceId');
    _next++;
    awaiting(deviceId);
  }

  @override
  Future<void> close() async {
    log.add('close');
    final s = _state;
    if (s != null && s.phase != CameraPhase.idle) {
      emit(CameraViewState(id: s.id, deviceId: s.deviceId));
    }
  }

  @override
  Future<void> answer(int requestId, {required bool allow}) async {
    log.add('answer $requestId $allow');
    final s = _state;
    if (s == null) return;
    if (!allow) {
      emit(CameraViewState(id: s.id, deviceId: s.deviceId, failure: CameraFailure.denied));
    } else {
      emit(CameraViewState(id: s.id, deviceId: s.deviceId, phase: CameraPhase.starting));
    }
  }
}

/// The camera interface of a client: one [FakeCameraSession] per session.
class FakeCameraClient implements CameraClient {
  final Map<(bool, String), FakeCameraSession> sessions = {};
  final incoming = StreamController<IncomingCameraRequest>.broadcast();

  /// The camera of a session as the test arranges it.
  FakeCameraSession of(String sessionId, {bool hosted = false}) =>
      sessions.putIfAbsent((hosted, sessionId), FakeCameraSession.new);

  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      of(sessionId, hosted: hosted);

  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => incoming.stream;
}
