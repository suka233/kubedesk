import 'client.dart';
import 'session.dart';

/// Stable reasons for an unavailable action or an unsuccessful switch.
enum ControlSwitchReason {
  unsupportedPlatform('unsupported_platform'),
  peerUnsupported('peer_unsupported'),
  hostUnavailable('host_unavailable'),
  busy('busy'),
  declined('declined'),
  timedOut('timed_out'),
  unavailable('unavailable'),
  credentialExpired('credential_expired'),
  credentialRejected('credential_rejected'),
  connectionFailed('connection_failed');

  const ControlSwitchReason(this.code);
  final String code;

  static ControlSwitchReason fromCode(String code) =>
      values.firstWhere((reason) => reason.code == code, orElse: () => connectionFailed);
}

class ControlSwitchAvailability {
  const ControlSwitchAvailability([this.reason]);

  final ControlSwitchReason? reason;
  bool get available => reason == null;
}

enum ControlSwitchPhase { requested, incoming, connecting, completed, failed }

/// One transition on the original session. Request IDs are scoped to that session.
class ControlSwitchEvent {
  const ControlSwitchEvent({
    required this.sessionId,
    required this.requestId,
    required this.phase,
    this.peerId,
    this.peerName,
    this.expiresAt,
    this.reason,
    this.newSessionId,
    this.newSession,
  });

  final String sessionId;
  final int requestId;
  final ControlSwitchPhase phase;
  final String? peerId;
  final String? peerName;
  final DateTime? expiresAt;
  final ControlSwitchReason? reason;
  final String? newSessionId;

  /// On the new controller, the live viewer to open using the normal session UI.
  final RemoteSession? newSession;
}

/// Desktop integration for the optional role-switch feature.
abstract interface class ControlSwitchAccess {
  Stream<ControlSwitchEvent> get controlSwitchEvents;

  /// Queries the current availability on an outgoing viewer.
  Future<ControlSwitchAvailability> controlSwitchAvailability(String sessionId);

  /// Starts a request from the original controller.
  Future<void> requestControlSwitch(String sessionId);

  /// Answers an incoming request while its local confirmation is pending.
  Future<void> answerControlSwitch(String sessionId, int requestId, {required bool allow});
}

extension KubeDeskControlSwitch on KubeDeskClient {
  ControlSwitchAccess? get controlSwitch => switch (this) {
    final ControlSwitchAccess access => access,
    _ => null,
  };
}
