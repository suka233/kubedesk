/// Administrator mode for a remote Windows portable app.
enum ElevationPhase {
  unavailable,
  available,
  waitingApproval,
  rejected,
  elevating,
  reconnecting,
  administrator,
  failed,
}

/// A request waiting for a decision from the person using the host.
class ElevationRequest {
  const ElevationRequest({
    required this.id,
    required this.peerId,
    required this.peerName,
    required this.fingerprint,
    required this.expiresAt,
  });

  final String id;
  final String peerId;
  final String peerName;
  final String fingerprint;
  final DateTime expiresAt;
}

/// Current host mode and, when applicable, a reason or a pending local request.
class ElevationState {
  const ElevationState(
    this.phase, {
    this.portable = false,
    this.reason,
    this.request,
  });

  final ElevationPhase phase;
  final bool portable;
  final String? reason;
  final ElevationRequest? request;

  bool get administrator => phase == ElevationPhase.administrator;
}

/// Optional constructor-independent capability of a controller session.
abstract interface class SessionElevationAccess {
  ElevationState get elevationState;
  Stream<ElevationState> get elevationChanges;
  bool get canRequestElevation;

  /// Starts local approval on the host and preserves this session across a successful handoff.
  Future<void> requestElevation();
}

/// Local Windows host flow. UAC runs after the person at the host grants consent.
abstract interface class WindowsElevationAccess {
  ElevationState get hostElevationState;
  Stream<ElevationState> get hostElevationChanges;

  Future<void> answerElevation(String requestId, {required bool allow});
  Future<void> endElevation();
}
