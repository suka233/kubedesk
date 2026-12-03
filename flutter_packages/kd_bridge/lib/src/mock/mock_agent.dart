import 'dart:async';

import '../api/agent_access.dart';
import '../api/client.dart';
import '../api/errors.dart';
import 'mock_host_security.dart';
import 'mock_options.dart';

/// In-memory agent access for previews: it can raise confirmation requests,
/// record activity and pretend that a local person took over the input.
///
/// Nothing here opens a real agent session; the `simulate*` methods are the
/// debug controls.
mixin MockHostAgentAccess on KubeDeskClient, MockHostSecurity implements HostAgentAccess {
  @override
  MockOptions get options;

  /// How long a confirmation waits for an answer in animated mode before the
  /// mock core refuses it.
  static const confirmationTimeout = Duration(seconds: 60);

  bool _agentEnabled = false;
  bool _agentPaused = false;
  int _agentSeq = 0;
  final _enabledEvents = StreamController<bool>.broadcast();
  final _pausedEvents = StreamController<bool>.broadcast();
  final _confirmationEvents = StreamController<AgentConfirmation>.broadcast();
  final _closedEvents = StreamController<String>.broadcast();
  final _activityEvents = StreamController<List<AgentActivity>>.broadcast();
  final List<AgentActivity> _activity = [];
  final Map<String, AgentConfirmation> _pending = {};
  final Set<String> _expired = {};
  final List<Timer> _agentTimers = [];

  /// Answers given through [answerAgentConfirmation], in order: `(id, allow)`.
  final List<(String, bool)> mockAgentAnswers = [];

  /// Confirmations nobody answered yet.
  List<AgentConfirmation> get mockPendingConfirmations => List.unmodifiable(_pending.values);

  @override
  bool get agentEnabled => _agentEnabled;
  @override
  Stream<bool> get agentEnabledChanges => _enabledEvents.stream;

  @override
  Future<void> setAgentEnabled(bool enabled) async {
    requireMockSettingsUnlocked();
    if (_agentEnabled == enabled) return;
    _agentEnabled = enabled;
    if (!enabled) {
      // Closing agent sessions drops what they were waiting for.
      final dropped = _pending.keys.toList();
      _pending.clear();
      _expired.clear();
      _setPaused(false);
      for (final id in dropped) {
        if (!_closedEvents.isClosed) _closedEvents.add(id);
      }
    }
    if (!_enabledEvents.isClosed) _enabledEvents.add(enabled);
  }

  @override
  Stream<AgentConfirmation> get agentConfirmations => _confirmationEvents.stream;
  @override
  Stream<String> get agentConfirmationsClosed => _closedEvents.stream;

  @override
  Future<void> answerAgentConfirmation(String id, {required bool allow}) async {
    final confirmation = _pending.remove(id);
    if (confirmation == null) {
      throw _expired.contains(id)
          ? const KdError(KdErrorCode.timeout, 'The request already timed out')
          : const KdError(KdErrorCode.notFound, 'Unknown confirmation');
    }
    mockAgentAnswers.add((id, allow));
    _record(
      confirmation.peerName,
      confirmation.method,
      allowed: allow,
      sessionId: confirmation.sessionId,
    );
  }

  @override
  bool get agentPaused => _agentPaused;
  @override
  Stream<bool> get agentPausedChanges => _pausedEvents.stream;

  @override
  List<AgentActivity> get currentAgentActivity => List.unmodifiable(_activity);
  @override
  Stream<List<AgentActivity>> get agentActivity => _activityEvents.stream;

  void _setPaused(bool paused) {
    if (_agentPaused == paused) return;
    _agentPaused = paused;
    if (!_pausedEvents.isClosed) _pausedEvents.add(paused);
  }

  void _record(String peerName, String method, {required bool allowed, String? sessionId}) {
    _activity.insert(
      0,
      AgentActivity(
        sessionId: sessionId ?? 'agent-session-1',
        peerName: peerName,
        method: method,
        allowed: allowed,
        // The activity list measures the age of a call against the wall clock,
        // so a call recorded on the demo clock would read as a date.
        at: DateTime.now(),
      ),
    );
    if (_activity.length > 50) _activity.removeRange(50, _activity.length);
    if (!_activityEvents.isClosed) _activityEvents.add(currentAgentActivity);
  }

  /// Raises a confirmation request on [agentConfirmations]. Returns null while
  /// agent access is off, because a disabled core never receives agent calls.
  ///
  /// The core refuses the call [timeout] from now (default
  /// [confirmationTimeout]); in animated mode a timer does that, otherwise
  /// [expireAgentConfirmation] does.
  AgentConfirmation? simulateAgentConfirmation({
    String peerName = 'Example agent',
    String method = 'exec',
    String summary = 'ls -la ~/projects',
    Duration timeout = confirmationTimeout,
  }) {
    if (!_agentEnabled) return null;
    final now = options.now();
    final confirmation = AgentConfirmation(
      id: 'agent-${++_agentSeq}',
      sessionId: 'agent-session-1',
      peerName: peerName,
      method: method,
      summary: summary,
      requestedAt: now,
      expiresAt: now.add(timeout),
    );
    _pending[confirmation.id] = confirmation;
    if (options.animate) {
      _agentTimers.add(Timer(timeout, () => expireAgentConfirmation(confirmation.id)));
    }
    if (!_confirmationEvents.isClosed) _confirmationEvents.add(confirmation);
    return confirmation;
  }

  /// The core gives up on a confirmation nobody answered: it counts as refused,
  /// a later answer reports `timeout`, and [agentConfirmationsClosed] fires.
  void expireAgentConfirmation(String id) {
    final confirmation = _pending.remove(id);
    if (confirmation == null) return;
    _expired.add(id);
    _record(
      confirmation.peerName,
      confirmation.method,
      allowed: false,
      sessionId: confirmation.sessionId,
    );
    if (!_closedEvents.isClosed) _closedEvents.add(id);
  }

  /// Adds one audited call to the activity list (newest first, at most 50).
  void simulateAgentActivity({
    String peerName = 'Example agent',
    String method = 'screenshot',
    bool allowed = true,
  }) {
    if (!_agentEnabled) return;
    _record(peerName, method, allowed: allowed);
  }

  /// Pretends that real local input paused (or resumed) the agent's pointer.
  void simulateAgentPaused(bool paused) {
    if (_agentEnabled) _setPaused(paused);
  }

  /// Cancels timers and closes the streams; part of the client's `dispose`.
  void disposeAgentAccess() {
    for (final timer in _agentTimers) {
      timer.cancel();
    }
    for (final controller in <StreamController<Object?>>[
      _enabledEvents,
      _pausedEvents,
      _confirmationEvents,
      _closedEvents,
      _activityEvents,
    ]) {
      unawaited(controller.close());
    }
  }
}
