import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// How a cast from this phone ended, for the note on the Nearby devices page.
@immutable
class CastEnd {
  const CastEnd({required this.target, required this.source, required this.reason});

  final CastTarget target;
  final CastSource source;

  /// Close reason or error code reported with the end; null when none was given.
  final String? reason;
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

  /// The phase of the cast with [id]; ended when it is not (or no longer) known.
  CastSendingPhase phaseOf(String id) => _tracked[id]?.phase ?? CastSendingPhase.ended;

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
      _forget(tracked, state.reason);
    } else {
      tracked.phase = state.phase;
    }
    notifyListeners();
  }

  void _forget(_Tracked tracked, String? reason) {
    unawaited(tracked.sub?.cancel());
    if (_tracked.remove(tracked.cast.id) == null) return;
    if (tracked.phase == CastSendingPhase.live && reason != 'local') {
      _lastEnd = CastEnd(target: tracked.cast.target, source: tracked.cast.source, reason: reason);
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
  _Tracked(this.cast) : phase = cast.currentState.phase;

  final CastSending cast;
  CastSendingPhase phase;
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
