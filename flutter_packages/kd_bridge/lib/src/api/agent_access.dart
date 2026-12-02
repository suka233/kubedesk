import 'client.dart';
import 'errors.dart';

/// A pending agent action that needs an individual local decision.
class AgentConfirmation {
  const AgentConfirmation({
    required this.id,
    required this.sessionId,
    required this.peerName,
    required this.method,
    required this.summary,
    required this.requestedAt,
    this.expiresAt,
  });

  final String id;
  final String sessionId;

  /// Display name or device ID of the authenticated agent controller.
  final String peerName;

  /// Structured method name, for example `exec`, `terminal.open` or `files.upload`.
  final String method;

  /// Human-readable details such as a command line or a destination path.
  final String summary;
  final DateTime requestedAt;

  /// When the core refuses the action if nobody answers.
  final DateTime? expiresAt;
}

/// One audited agent call on this host.
class AgentActivity {
  const AgentActivity({
    required this.sessionId,
    required this.peerName,
    required this.method,
    required this.allowed,
    required this.at,
  });

  final String sessionId;
  final String peerName;
  final String method;

  /// False when policy, the local user or a pause rejected the call.
  final bool allowed;
  final DateTime at;
}

/// Host-side opt-in for structured agent access. Disabled by default.
abstract interface class HostAgentAccess {
  bool get agentEnabled;
  Stream<bool> get agentEnabledChanges;

  /// Persists the choice. Disabling also closes active agent sessions.
  Future<void> setAgentEnabled(bool enabled);

  /// Actions waiting for the local user; each must be answered once.
  Stream<AgentConfirmation> get agentConfirmations;
  Future<void> answerAgentConfirmation(String id, {required bool allow});

  /// IDs of confirmations the core resolved without a local answer
  /// (timeout, session ended, access disabled); close their prompts.
  Stream<String> get agentConfirmationsClosed;

  /// True while real local input has paused agent coordinate input.
  bool get agentPaused;
  Stream<bool> get agentPausedChanges;

  /// Most recent calls first, at most 50 entries.
  List<AgentActivity> get currentAgentActivity;
  Stream<List<AgentActivity>> get agentActivity;
}

extension KubeDeskClientAgentAccess on KubeDeskClient {
  HostAgentAccess get agentAccess {
    final value = this;
    if (value is HostAgentAccess) return value as HostAgentAccess;
    throw const KdError('unsupported', 'Agent access is unavailable');
  }
}
