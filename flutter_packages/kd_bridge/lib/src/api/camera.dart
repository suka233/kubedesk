import 'client.dart';

enum CameraPhase { idle, requesting, awaitingConsent, starting, viewing }

enum CameraFailure {
  policyDisabled('camera_policy_disabled'),
  denied('camera_denied'),
  permissionDenied('camera_permission_denied'),
  busy('camera_busy'),
  notFound('camera_not_found'),
  unavailable('camera_unavailable'),
  timeout('camera_timeout'),
  failed('camera_failed'),
  revoked('camera_revoked');

  const CameraFailure(this.code);
  final String code;
}

class CameraResolution {
  const CameraResolution(this.width, this.height);
  final int width;
  final int height;
}

class CameraDevice {
  const CameraDevice({required this.id, required this.name, required this.resolutions});
  final int id;
  final String name;
  final List<CameraResolution> resolutions;
}

/// Consent and viewing state for one session. The texture is ready after a frame arrives.
class CameraViewState {
  const CameraViewState({
    this.id = 0,
    this.deviceId = 0,
    this.phase = CameraPhase.idle,
    this.failure,
    this.textureId,
    this.width,
    this.height,
  });

  final int id;
  final int deviceId;
  final CameraPhase phase;
  final CameraFailure? failure;
  final int? textureId;
  final int? width;
  final int? height;
}

class IncomingCameraRequest {
  const IncomingCameraRequest({
    required this.sessionId,
    required this.requestId,
    required this.deviceId,
  });
  final String sessionId;
  final int requestId;
  final int deviceId;
}

abstract interface class CameraSession {
  /// Null until the session's camera capability is available.
  CameraViewState? get state;
  Stream<CameraViewState?> get changes;
  Future<CameraViewState?> refresh();

  /// Controller operations. Open and switch queue one request and report its outcome in [changes].
  Future<List<CameraDevice>> listCameras();
  Future<void> open(int deviceId);
  Future<void> switchCamera(int deviceId);

  /// Cancels a pending request or closes an open camera from either side.
  Future<void> close();

  /// Host operation. The decision applies only to the given pending request.
  Future<void> answer(int requestId, {required bool allow});
}

abstract interface class CameraClient {
  CameraSession sessionCamera(String sessionId, {bool hosted = false});
  Stream<IncomingCameraRequest> get incomingCameraRequests;
}

extension KubeDeskClientCamera on KubeDeskClient {
  CameraClient? get camera {
    final value = this;
    return value is CameraClient ? value as CameraClient : null;
  }
}
