import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Latest value of a stream as a [ValueListenable].
class StreamValue<T> extends ChangeNotifier implements ValueListenable<T> {
  StreamValue(Stream<T> stream, this._value) {
    _sub = stream.listen((v) {
      _value = v;
      notifyListeners();
    });
  }

  late final StreamSubscription<T> _sub;
  T _value;

  @override
  T get value => _value;

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Notifies once for every frame of the fallback frame stream.
class FrameTicker extends ChangeNotifier {
  FrameTicker(Stream<ui.Image>? frames) {
    _sub = frames?.listen((_) => notifyListeners());
  }

  StreamSubscription<ui.Image>? _sub;

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

/// The display of [displays] that is shown when [activeId] is the one asked
/// for: that one, else the primary, else the first; null when there is none.
RemoteDisplay? pickCurrentDisplay(List<RemoteDisplay> displays, int? activeId) {
  if (displays.isEmpty) return null;
  for (final d in displays) {
    if (d.id == activeId) return d;
  }
  for (final d in displays) {
    if (d.primary) return d;
  }
  return displays.first;
}

/// All the live values of one [RemoteSession] the page needs, bundled so they
/// are created and disposed together.
class SessionLive {
  SessionLive(this.session)
    : state = StreamValue(session.state, session.currentState),
      stats = StreamValue(session.stats, session.currentStats),
      displays = StreamValue(session.displays, session.currentDisplays),
      activeDisplay = StreamValue(
        session.activeDisplayChanges,
        session.activeDisplayId,
      ),
      cursor = StreamValue(session.cursor, session.currentCursor),
      viewOnly = StreamValue(session.viewOnlyChanges, session.viewOnly),
      canAddVirtualDisplay = switch (session.displayAccess) {
        final access? => StreamValue(
          access.virtualDisplayAvailabilityChanges,
          access.canAddVirtualDisplay,
        ),
        null => ValueNotifier(false),
      },
      frames = FrameTicker(session.frames);

  final RemoteSession session;
  final StreamValue<SessionState> state;
  final StreamValue<SessionStats> stats;
  final StreamValue<List<RemoteDisplay>> displays;
  final StreamValue<int?> activeDisplay;
  final StreamValue<RemoteCursor> cursor;
  final StreamValue<bool> viewOnly;

  /// The other computer would create a virtual display for this session now.
  final ValueListenable<bool> canAddVirtualDisplay;
  final FrameTicker frames;

  /// The display currently shown, or null while none is known.
  RemoteDisplay? get currentDisplay => pickCurrentDisplay(displays.value, activeDisplay.value);

  bool get connected => state.value.kind == SessionStateKind.connected;

  void dispose() {
    state.dispose();
    stats.dispose();
    displays.dispose();
    activeDisplay.dispose();
    cursor.dispose();
    viewOnly.dispose();
    if (canAddVirtualDisplay case final ChangeNotifier notifier) notifier.dispose();
    frames.dispose();
  }
}
