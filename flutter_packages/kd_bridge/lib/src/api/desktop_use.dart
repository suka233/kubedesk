import 'collaboration.dart';

extension CollaborationDesktopUse on CollaborationState {
  /// The other controllers, without the local user.
  Iterable<CollaborationParticipant> get otherControllers => participants.where(
    (p) => p.id != selfId && p.kind != CollaborationParticipantKind.local,
  );

  /// Whether this viewer can end the session of [participant].
  bool canDisconnect(CollaborationParticipant participant) =>
      canDisconnectOthers &&
      participant.id != selfId &&
      participant.kind != CollaborationParticipantKind.local;
}

/// Decides when somebody who has just connected is told that others are using the desktop
/// for remote applications or a window match. Use that begins later is not announced.
class DesktopUseNotice {
  DesktopUseNotice(this._clock);

  /// The roster, the grants and the displays arrive within this time of connecting.
  static const _settling = Duration(seconds: 5);

  final Duration Function() _clock;
  Duration? _connectedAt;
  bool _answered = false;

  /// Whether the notice is up.
  bool get open => _open;
  bool _open = false;

  /// Who uses the desktop. Empty when the host lets this viewer know only that it is in use.
  List<CollaborationParticipant> get people => _people;
  List<CollaborationParticipant> _people = const [];

  /// Whether this viewer can disconnect them.
  bool get canTakeOver => _canTakeOver;
  bool _canTakeOver = false;

  /// Follows the session. [matched] tells whether the desktop has the size of somebody
  /// else's window, which every viewer can see.
  void update(CollaborationState state, {required bool matched}) {
    if (state.selfId == null) return;
    final now = _clock();
    final connectedAt = _connectedAt ??= now;
    final others = state.otherControllers.toList();
    _canTakeOver = state.canDisconnectOthers;
    final bool inUse;
    if (_canTakeOver) {
      _people = [
        for (final p in others)
          if (p.remoteApps.isNotEmpty || p.matchingWindow) p,
      ];
      inUse = _people.isNotEmpty;
    } else {
      _people = others.length == 1 ? others : const [];
      inUse = state.disconnectSupported && matched && others.isNotEmpty;
    }
    if (_open && !inUse) dismiss();
    if (inUse && !_answered && now - connectedAt <= _settling) _open = true;
  }

  void dismiss() {
    _open = false;
    _answered = true;
  }
}
