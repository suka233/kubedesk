import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// How long a pointer stays where it is before it starts to fade.
const Duration kPointerIdle = Duration(seconds: 3);

/// How long the fade of an idle pointer takes.
const Duration kPointerFade = Duration(milliseconds: 700);

/// How long a pointer takes to fade when its owner hides it.
const Duration kPointerHide = Duration(milliseconds: 180);

/// How long an indication (a ripple) lives, and how long its name is kept.
const Duration kRippleLife = Duration(milliseconds: 800);
const Duration kRippleName = Duration(milliseconds: 1100);

/// One other participant's pointer: where the host last said it was, and where
/// it is drawn, which closes in on that between frames.
class PointerTrack {
  PointerTrack(this.participantId, this.displayId, this.target, Duration now)
    : shown = target,
      lastMove = now;

  final int participantId;
  int displayId;

  /// Display-relative fractions, 0 to 1, as the host reported them.
  Offset target;

  /// Where the pointer is drawn (same fractions).
  Offset shown;
  Duration lastMove;

  /// Set when the owner hid the pointer.
  Duration? hiddenAt;

  /// 1 while the pointer is fresh, then down to 0.
  double alphaAt(Duration now) {
    final hidden = hiddenAt;
    if (hidden != null) {
      return (1 - (now - hidden).inMicroseconds / kPointerHide.inMicroseconds).clamp(0.0, 1.0);
    }
    final idle = now - lastMove;
    if (idle <= kPointerIdle) return 1;
    return (1 - (idle - kPointerIdle).inMicroseconds / kPointerFade.inMicroseconds).clamp(
      0.0,
      1.0,
    );
  }
}

/// A "look here" from one participant: it lives from [start].
class Ripple {
  const Ripple(this.participantId, this.displayId, this.at, this.start);

  final int participantId;
  final int displayId;

  /// Display-relative fractions.
  final Offset at;
  final Duration start;
}

/// The moving parts of the session picture that belong to other people: their
/// pointers and indications. It repaints the overlay that draws them without
/// touching the rest of the page, and says when nothing moves any more so that
/// no frame is spent on it.
class CollabScene extends ChangeNotifier {
  CollabScene(this._clock);

  final Duration Function() _clock;
  final Map<int, PointerTrack> _tracks = {};
  final List<Ripple> _ripples = [];
  Duration _last = Duration.zero;
  bool _disposed = false;

  /// Pointers glide between the samples of the host. Off (for a person who asked
  /// the system for less motion) they jump from one sample to the next.
  bool smooth = true;

  /// The most indications kept at once; the oldest one goes first.
  static const int maxRipples = 8;

  Duration get now => _clock();
  Iterable<PointerTrack> get tracks => _tracks.values;
  Iterable<Ripple> get ripples => _ripples;

  /// A pointer sample from a participant; no point hides the pointer.
  void movePointer(CollaborationPointer pointer) {
    final id = pointer.participantId;
    final point = pointer.point;
    if (point == null) {
      _tracks[id]?.hiddenAt = now;
    } else {
      final at = Offset(point.x.clamp(0.0, 1.0), point.y.clamp(0.0, 1.0));
      final track = _tracks[id];
      if (track == null) {
        _tracks[id] = PointerTrack(id, point.displayId, at, now);
      } else {
        if (track.displayId != point.displayId || track.hiddenAt != null) track.shown = at;
        track
          ..displayId = point.displayId
          ..target = at
          ..lastMove = now
          ..hiddenAt = null;
      }
    }
    _wake();
  }

  /// An indication.
  void addSignal(CollaborationPointer signal) {
    final point = signal.point;
    if (point == null) return;
    _ripples.add(
      Ripple(
        signal.participantId,
        point.displayId,
        Offset(point.x.clamp(0.0, 1.0), point.y.clamp(0.0, 1.0)),
        now,
      ),
    );
    while (_ripples.length > maxRipples) {
      _ripples.removeAt(0);
    }
    _wake();
  }

  /// Drops the pointers and indications of everyone who is not in [present].
  void retain(Set<int> present) {
    final before = _tracks.length + _ripples.length;
    _tracks.removeWhere((id, _) => !present.contains(id));
    _ripples.removeWhere((r) => !present.contains(r.participantId));
    if (_tracks.length + _ripples.length != before) _wake();
  }

  /// Forgets everything, for a session that left collaboration.
  void clear() {
    if (_tracks.isEmpty && _ripples.isEmpty) return;
    _tracks.clear();
    _ripples.clear();
    _wake();
  }

  /// Whether anything is still moving or fading: the overlay keeps asking for
  /// frames while it is.
  bool get animating => _tracks.isNotEmpty || _ripples.isNotEmpty;

  /// Moves every pointer a step toward where it should be, and forgets what has
  /// faded out. Called once per frame while [animating].
  void advance() {
    final t = now;
    final dt = t > _last ? t - _last : Duration.zero;
    _last = t;
    // The host reports about 30 times a second; closing in on each report in
    // about 50 ms makes the pointer glide through them.
    final k = 1 - math.exp(-dt.inMicroseconds / Duration.microsecondsPerSecond / 0.05);
    for (final track in _tracks.values) {
      if (track.hiddenAt != null) continue;
      track.shown = smooth ? Offset.lerp(track.shown, track.target, k)! : track.target;
    }
    _tracks.removeWhere((_, track) => track.alphaAt(t) <= 0);
    _ripples.removeWhere((r) => t - r.start > kRippleName);
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
