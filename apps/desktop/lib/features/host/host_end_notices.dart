import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../util/second_clock.dart';

/// What ended an incoming session, as far as this computer can tell.
enum HostEndCause {
  /// The controller closed the session normally.
  controllerLeft,

  /// The person at this computer disconnected it.
  endedHere,

  /// Another controller disconnected it.
  participant,

  /// This app, the background service or the computer shut down.
  hostShutdown,

  /// The controller did nothing for longer than the idle limit.
  idle,

  /// An administrator or a policy change ended it.
  policy,

  /// The link broke.
  network,

  /// The two sides disagreed about the session protocol.
  protocolError,

  /// The session closed with an authentication failure.
  authFailed,

  /// A permission the session needed was refused.
  permissionDenied,

  /// One side failed internally.
  internalError,

  /// No code, or a code this version does not know.
  other,
}

/// Maps the stable reason code of a [HostSessionEnd].
HostEndCause hostEndCauseOf(String reason) => switch (reason) {
  HostSessionEndReason.normal => HostEndCause.controllerLeft,
  HostSessionEndReason.disconnectedByHost => HostEndCause.endedHere,
  HostSessionEndReason.disconnectedByParticipant => HostEndCause.participant,
  HostSessionEndReason.hostShutdown => HostEndCause.hostShutdown,
  HostSessionEndReason.idleTimeout => HostEndCause.idle,
  HostSessionEndReason.endedByPolicy => HostEndCause.policy,
  HostSessionEndReason.network => HostEndCause.network,
  HostSessionEndReason.protocolError => HostEndCause.protocolError,
  HostSessionEndReason.authFailed => HostEndCause.authFailed,
  HostSessionEndReason.permissionDenied => HostEndCause.permissionDenied,
  HostSessionEndReason.internalError => HostEndCause.internalError,
  _ => HostEndCause.other,
};

/// One finished incoming session, to tell the person at this computer.
@immutable
class HostEndNotice {
  const HostEndNotice({
    required this.cause,
    required this.controller,
    required this.at,
    this.idleMinutes = 0,
    this.by,
  });

  final HostEndCause cause;

  /// The controller as it was last seen in the session list.
  final HostSessionInfo controller;

  /// When the session ended, on the shared clock of [SecondClock].
  final DateTime at;

  /// For an idle ending: the limit in force (the stricter of the local and the
  /// server value), 0 when it is not known.
  final int idleMinutes;

  /// The name of the controller that disconnected this one, for that ending.
  final String? by;

  /// Endings the person caused or expects need only a glance, not a notice that
  /// stays.
  bool get routine => cause == HostEndCause.endedHere || cause == HostEndCause.controllerLeft;

  /// Whether the interface should still show the notice at [now].
  bool visibleAt(DateTime now) => !routine || now.difference(at) < HostEndNotices.routineLifetime;
}

/// The latest ending of an incoming session, kept until it is dismissed or
/// replaced (a routine ending stops being shown after [routineLifetime]; see
/// [HostEndNotice.visibleAt]). One per client, shared by the bars of every
/// window.
///
/// Depends on the optional [HostPanel] of the client; without it nothing is
/// tracked.
class HostEndNotices extends ChangeNotifier {
  HostEndNotices._(this.client) {
    final panel = client.hostPanel;
    if (panel == null) return;
    // Both streams end with the client; nothing else has to cancel them.
    client.hostSessions.listen(_remember);
    panel.hostSessionEnds.listen(_onEnd);
    _remember(client.currentHostSessions);
  }

  static final Expando<HostEndNotices> _all = Expando('HostEndNotices');

  /// The shared instance of [client], created on first use. Create it before
  /// sessions start: the controller is learned from the session list.
  static HostEndNotices of(KubeDeskClient client) => _all[client] ??= HostEndNotices._(client);

  /// How long a routine ending stays.
  static const Duration routineLifetime = Duration(seconds: 10);

  final KubeDeskClient client;
  final Map<String, HostSessionInfo> _known = {};
  final Set<String> _swapped = {};
  HostEndNotice? _current;

  /// The notice to show, or null.
  HostEndNotice? get current => _current;

  void dismiss() {
    if (_current == null) return;
    _current = null;
    notifyListeners();
  }

  /// [sessionId] ends because the controller and this computer swapped places:
  /// that is not news, as the new session says what is going on. Whether the
  /// ending was seen already or comes next, nothing is told about it.
  void markSwapped(String sessionId) {
    _swapped.add(sessionId);
    if (_current?.controller.sessionId == sessionId) dismiss();
  }

  void _remember(List<HostSessionInfo> sessions) {
    for (final s in sessions) {
      _known[s.sessionId] = s;
    }
  }

  void _onEnd(HostSessionEnd end) {
    if (_swapped.remove(end.sessionId)) {
      _known.remove(end.sessionId);
      return;
    }
    // A session the list never showed (the app started in between) has no
    // name; the notice then says so instead of staying silent.
    final controller =
        _known.remove(end.sessionId) ??
        HostSessionInfo(
          sessionId: end.sessionId,
          controllerName: '',
          controllerId: '',
          startedAt: DateTime.now(),
          permissions: const {},
        );
    final cause = hostEndCauseOf(end.reason);
    final security = client.hostSecurityAccess?.hostSecurity;
    final limits = [
      security?.idleDisconnectMinutes ?? 0,
      security?.serverIdleDisconnectMinutes ?? 0,
    ].where((m) => m > 0);
    _current = HostEndNotice(
      cause: cause,
      controller: controller,
      at: SecondClock.currentTime(),
      idleMinutes: cause == HostEndCause.idle && limits.isNotEmpty
          ? limits.reduce((a, b) => a < b ? a : b)
          : 0,
      by: end.disconnectedBy,
    );
    notifyListeners();
  }
}
