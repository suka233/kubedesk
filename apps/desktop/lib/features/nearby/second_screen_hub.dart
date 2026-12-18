import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// How a second screen that was in use came to an end, for the note on the page.
@immutable
class SecondScreenEnd {
  const SecondScreenEnd({required this.peerName, required this.reason});

  final String peerName;

  /// What the session said when it ended; null when it said nothing.
  final String? reason;
}

/// What the application knows about second screens now: whether this computer could be the host
/// of one, which second screens are set up and in which phase each is. The page of Nearby devices
/// reads it, so the list follows the screens as they connect, drop and come back.
class SecondScreenHub extends ChangeNotifier {
  SecondScreenHub._(this.api) : _support = api.hostSupport {
    _supportSub = api.hostSupportChanges.listen((support) {
      _support = support;
      notifyListeners();
    });
    _sessionsSub = api.sessions.listen(_onSessions);
  }

  static final Expando<SecondScreenHub> _hubs = Expando('SecondScreenHub');

  /// The hub of [api]; one for as long as that interface lives.
  static SecondScreenHub of(SecondScreenApi api) => _hubs[api] ??= SecondScreenHub._(api);

  /// The hub of the running client.
  static SecondScreenHub get current => of(KubeDeskClient.instance.secondScreen);

  final SecondScreenApi api;
  late final StreamSubscription<SecondScreenHostSupport> _supportSub;
  late final StreamSubscription<List<SecondScreenSession>> _sessionsSub;
  SecondScreenHostSupport _support;
  List<SecondScreenSession> _sessions = const [];
  final Map<String, StreamSubscription<SecondScreenPhase>> _phaseSubs = {};
  final Map<String, SecondScreenPhase> _phases = {};
  final Set<String> _wasLive = {};
  final Map<String, SecondScreenSession> _known = {};
  SecondScreenEnd? _lastEnd;

  /// Whether this device could be the host of a second screen, and if not why.
  SecondScreenHostSupport get hostSupport => _support;

  /// The second screens that are set up, in the order they started.
  List<SecondScreenSession> get sessions => _sessions;

  /// The phase of [session] now; the snapshot's own when no change came since.
  SecondScreenPhase phaseOf(SecondScreenSession session) =>
      _phases[session.id] ?? session.currentPhase;

  /// The last second screen that was in use and then ended, until its note is dismissed.
  SecondScreenEnd? get lastEnd => _lastEnd;

  void dismissEnd() {
    if (_lastEnd == null) return;
    _lastEnd = null;
    notifyListeners();
  }

  void _onSessions(List<SecondScreenSession> sessions) {
    _sessions = sessions.where((s) => s.currentPhase != SecondScreenPhase.ended).toList();
    final ids = {for (final s in _sessions) s.id};
    for (final s in sessions) {
      if (s.currentPhase == SecondScreenPhase.ended) {
        _noteEnd(s);
        continue;
      }
      _known[s.id] = s;
      _phases[s.id] = s.currentPhase;
      if (s.currentPhase == SecondScreenPhase.live) _wasLive.add(s.id);
      _phaseSubs.putIfAbsent(
        s.id,
        () => s.phase.listen((phase) {
          _phases[s.id] = phase;
          if (phase == SecondScreenPhase.live) _wasLive.add(s.id);
          notifyListeners();
        }),
      );
    }
    for (final id in _phaseSubs.keys.where((id) => !ids.contains(id)).toList()) {
      if (_known.remove(id) case final previous?) _noteEnd(previous);
      unawaited(_phaseSubs.remove(id)!.cancel());
      _phases.remove(id);
      _wasLive.remove(id);
    }
    notifyListeners();
  }

  void _noteEnd(SecondScreenSession screen) {
    if (!_wasLive.remove(screen.id)) return;
    _lastEnd = SecondScreenEnd(peerName: screen.peerName, reason: screen.endReason);
  }

  @override
  void dispose() {
    unawaited(_supportSub.cancel());
    unawaited(_sessionsSub.cancel());
    for (final sub in _phaseSubs.values) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
