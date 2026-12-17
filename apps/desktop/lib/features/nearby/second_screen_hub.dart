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
  final Set<String> _stoppedHere = {};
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

  /// The last second screen that was in use and then ended without being stopped here; null when
  /// there is none or its note was dismissed.
  SecondScreenEnd? get lastEnd => _lastEnd;

  void dismissEnd() {
    if (_lastEnd == null) return;
    _lastEnd = null;
    notifyListeners();
  }

  /// Stops [session], and remembers that it was stopped here, so that no note is made of it.
  Future<void> stop(SecondScreenSession session) {
    _stoppedHere.add(session.id);
    return session.stop();
  }

  void _onSessions(List<SecondScreenSession> sessions) {
    _sessions = sessions;
    final ids = {for (final s in sessions) s.id};
    for (final s in sessions) {
      _known[s.id] = s;
      _phases[s.id] = s.currentPhase;
      if (s.currentPhase == SecondScreenPhase.live) _wasLive.add(s.id);
      _phaseSubs.putIfAbsent(
        s.id,
        () => s.phase.listen((phase) {
          _phases[s.id] = phase;
          if (phase == SecondScreenPhase.live) _wasLive.add(s.id);
          if (phase == SecondScreenPhase.ended) _noteEnd(s.id);
          notifyListeners();
        }),
      );
    }
    for (final id in _phaseSubs.keys.where((id) => !ids.contains(id)).toList()) {
      _noteEnd(id);
      unawaited(_phaseSubs.remove(id)!.cancel());
      _phases.remove(id);
      _known.remove(id);
      _wasLive.remove(id);
      _stoppedHere.remove(id);
    }
    notifyListeners();
  }

  /// A second screen that was in use ends: a note, unless it was this device that stopped it.
  void _noteEnd(String id) {
    final screen = _known[id];
    if (screen == null || !_wasLive.remove(id) || _stoppedHere.contains(id)) return;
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
