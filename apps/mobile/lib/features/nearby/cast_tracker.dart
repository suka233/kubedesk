import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// How a cast from this phone ended, for the note on the Nearby devices page.
@immutable
class CastEnd {
  const CastEnd({
    required this.target,
    required this.source,
    required this.reason,
    this.broadcast = false,
  });

  final CastTarget target;
  final CastSource source;

  /// Why the cast ended; null when no reason was given.
  final CastEndReason? reason;

  /// The cast was a system broadcast (an iPhone or iPad).
  final bool broadcast;
}

/// What the app knows about casting right now: whether this phone receives, which casts it
/// sends and in which phase, and how the last one ended. Pages, the home entry and the bar
/// that stays on top of every page read it, so they always agree.
class CastTracker extends ChangeNotifier {
  CastTracker(this.cast) : _receiver = cast.currentReceiverState {
    _receiverSub = cast.receiverState.listen((state) {
      _receiver = state;
      notifyListeners();
    });
    // What is sending already is known at once, not when the first report arrives.
    _onSending(cast.currentSending);
    _sendingSub = cast.sending.listen(_onSending);
  }

  final CastApi cast;
  late final StreamSubscription<CastReceiverState> _receiverSub;
  late final StreamSubscription<List<CastSending>> _sendingSub;
  CastReceiverState _receiver;
  final Map<String, _Tracked> _tracked = {};
  CastEnd? _lastEnd;

  CastReceiverState get receiver => _receiver;

  /// Casts that have not ended, in the order they started.
  List<CastSending> get sending => [for (final t in _tracked.values) t.cast];

  /// Casts that are showing on the other device now.
  List<CastSending> get live => [
    for (final t in _tracked.values)
      if (t.phase == CastSendingPhase.live) t.cast,
  ];

  /// Casts of an iPhone or iPad that are prepared and wait for the person to start the system
  /// broadcast.
  List<CastSending> get awaitingBroadcast => [
    for (final t in _tracked.values)
      if (t.phase == CastSendingPhase.waitingBroadcast) t.cast,
  ];

  /// Casts that wait for the other device to allow them, which is where the security code is
  /// compared. A cast that goes in with a cast code or from a trusted device does not wait.
  List<CastSending> get awaitingApproval => [
    for (final t in _tracked.values)
      if (t.phase == CastSendingPhase.waitingApproval && t.sas != null) t.cast,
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
        ..sas = state.sas
        ..broadcast |= state.phase == CastSendingPhase.waitingBroadcast;
    }
    notifyListeners();
  }

  void _forget(_Tracked tracked, CastEndReason? reason) {
    unawaited(tracked.sub?.cancel());
    if (_tracked.remove(tracked.cast.id) == null) return;
    if (tracked.phase == CastSendingPhase.live && reason != CastEndReason.localStop) {
      _lastEnd = CastEnd(
        target: tracked.cast.target,
        source: tracked.cast.source,
        reason: reason,
        broadcast: tracked.broadcast,
      );
    }
  }

  @override
  void dispose() {
    unawaited(_receiverSub.cancel());
    unawaited(_sendingSub.cancel());
    for (final t in _tracked.values) {
      unawaited(t.sub?.cancel());
    }
    super.dispose();
  }

  /// The tracker of the app, which [CastScope] provides.
  static CastTracker of(BuildContext context) {
    final inherited = context.dependOnInheritedWidgetOfExactType<_CastTrackerScope>();
    assert(inherited != null, 'No CastScope above this widget.');
    return inherited!.notifier!;
  }

  /// Like [of], null where there is no [CastScope].
  static CastTracker? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CastTrackerScope>()?.notifier;
}

class _Tracked {
  _Tracked(this.cast)
    : phase = cast.currentState.phase,
      sas = cast.currentState.sas,
      broadcast = cast.currentState.phase == CastSendingPhase.waitingBroadcast;

  final CastSending cast;
  CastSendingPhase phase;
  String? sas;

  /// The cast waited for a system broadcast at some point.
  bool broadcast;
  StreamSubscription<CastSendingState>? sub;
}

class _CastTrackerScope extends InheritedNotifier<CastTracker> {
  const _CastTrackerScope({required CastTracker tracker, required super.child})
    : super(notifier: tracker);
}

/// Makes a [CastTracker] for [cast] and hands it to everything below.
class CastTrackerHost extends StatefulWidget {
  const CastTrackerHost({super.key, required this.cast, required this.builder});

  final CastApi cast;

  /// Builds what lies below, with the tracker in scope.
  final Widget Function(BuildContext context, CastTracker tracker) builder;

  @override
  State<CastTrackerHost> createState() => _CastTrackerHostState();
}

class _CastTrackerHostState extends State<CastTrackerHost> {
  late CastTracker _tracker = CastTracker(widget.cast);

  @override
  void didUpdateWidget(CastTrackerHost old) {
    super.didUpdateWidget(old);
    if (old.cast != widget.cast) {
      _tracker.dispose();
      _tracker = CastTracker(widget.cast);
    }
  }

  @override
  void dispose() {
    _tracker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CastTrackerScope(
    tracker: _tracker,
    child: Builder(builder: (context) => widget.builder(context, _tracker)),
  );
}
