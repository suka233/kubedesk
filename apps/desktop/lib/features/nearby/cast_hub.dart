import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// How a cast from this computer ended, for the note on the Nearby devices page.
@immutable
class CastEnd {
  const CastEnd({required this.target, required this.source, required this.reason});

  final CastTarget target;
  final CastSource source;

  /// Why the cast ended; null when no reason was given.
  final CastEndReason? reason;
}

/// What the application knows about casting right now: whether this computer receives, which
/// casts it sends and in which phase, the devices it could cast to, and how the last cast
/// ended. The page, the bar in every window, the small window on top of all others and the
/// home entry read it, so they always agree.
class CastHub extends ChangeNotifier {
  CastHub._(this.cast) : _receiver = cast.currentReceiverState {
    _receiverSub = cast.receiverState.listen((state) {
      _receiver = state;
      notifyListeners();
    });
    // What is sending already is known at once, not when the first report arrives.
    _onSending(cast.currentSending);
    _sendingSub = cast.sending.listen(_onSending);
  }

  static final Expando<CastHub> _hubs = Expando('CastHub');

  /// The hub of [cast]; one for as long as that cast interface lives.
  static CastHub of(CastApi cast) => _hubs[cast] ??= CastHub._(cast);

  /// The hub of the running client.
  static CastHub get current => of(KubeDeskClient.instance.cast);

  final CastApi cast;
  late final StreamSubscription<CastReceiverState> _receiverSub;
  late final StreamSubscription<List<CastSending>> _sendingSub;
  StreamSubscription<List<CastTarget>>? _targetsSub;
  int _targetWatchers = 0;
  CastReceiverState _receiver;
  List<CastTarget> _targets = const [];
  bool _targetsKnown = false;
  final Map<String, _Tracked> _tracked = {};
  CastEnd? _lastEnd;

  CastReceiverState get receiver => _receiver;

  /// The devices this computer could cast to, as the last report had them.
  List<CastTarget> get targets => _targets;

  /// Whether the first list of devices has come.
  bool get targetsKnown => _targetsKnown;

  /// Browses while a Nearby page needs targets. Call the returned function on dispose.
  VoidCallback watchTargets() {
    _targetWatchers++;
    _targetsSub ??= cast.targets.listen((list) {
      _targets = list;
      _targetsKnown = true;
      notifyListeners();
    }, onError: (Object _) {});
    return () {
      if (--_targetWatchers > 0) return;
      unawaited(_targetsSub?.cancel());
      _targetsSub = null;
      _targets = const [];
      _targetsKnown = false;
    };
  }

  /// Casts that have not ended, in the order they started.
  List<CastSending> get sending => [for (final t in _tracked.values) t.cast];

  /// Casts that are showing on the other device now.
  List<CastSending> get live => [
    for (final t in _tracked.values)
      if (t.phase == CastSendingPhase.live) t.cast,
  ];

  /// The phase of the cast with [id]; ended when it is not (or no longer) known.
  CastSendingPhase phaseOf(String id) => _tracked[id]?.phase ?? CastSendingPhase.ended;

  /// The security code of the cast with [id], to compare with the one the other device shows
  /// while it is asked to allow; null when it is not waiting for that.
  String? sasOf(String id) => _tracked[id]?.sas;

  /// The last cast that ran and then ended without being stopped here; null when there is none
  /// or it was dismissed.
  CastEnd? get lastEnd => _lastEnd;

  void dismissEnd() {
    if (_lastEnd == null) return;
    _lastEnd = null;
    notifyListeners();
  }

  void _onSending(List<CastSending> list) {
    final ids = {for (final c in list) c.id};
    for (final c in list) {
      if (_tracked.containsKey(c.id)) continue;
      final tracked = _Tracked(c);
      _tracked[c.id] = tracked;
      tracked.sub = c.state.listen((state) => _onState(tracked, state));
      // The state may have been "ended" already, which forgot the cast before it had a
      // subscription to cancel.
      if (!_tracked.containsKey(c.id)) unawaited(tracked.sub!.cancel());
    }
    // A cast that left the list without a word of its own is over.
    for (final id in _tracked.keys.where((id) => !ids.contains(id)).toList()) {
      _forget(_tracked[id]!, null);
    }
    notifyListeners();
  }

  void _onState(_Tracked tracked, CastSendingState state) {
    if (state.phase == CastSendingPhase.ended) {
      _forget(tracked, state.endReason);
    } else {
      tracked
        ..phase = state.phase
        ..sas = state.sas;
    }
    notifyListeners();
  }

  void _forget(_Tracked tracked, CastEndReason? reason) {
    unawaited(tracked.sub?.cancel());
    if (_tracked.remove(tracked.cast.id) == null) return;
    if (tracked.phase == CastSendingPhase.live && reason != CastEndReason.localStop) {
      _lastEnd = CastEnd(target: tracked.cast.target, source: tracked.cast.source, reason: reason);
    }
  }

  /// Stops every cast this computer sends.
  Future<void> stopAll() => cast.stopSending();

  @override
  void dispose() {
    unawaited(_receiverSub.cancel());
    unawaited(_sendingSub.cancel());
    unawaited(_targetsSub?.cancel());
    for (final t in _tracked.values) {
      unawaited(t.sub?.cancel());
    }
    super.dispose();
  }
}

class _Tracked {
  _Tracked(this.cast) : phase = cast.currentState.phase, sas = cast.currentState.sas;

  final CastSending cast;
  CastSendingPhase phase;
  String? sas;
  StreamSubscription<CastSendingState>? sub;
}
