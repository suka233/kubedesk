import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'session_collab.dart';

/// How long the name of an author stays after the stroke ended, and how long it
/// takes to fade out after that.
const Duration kInkNameHold = Duration(milliseconds: 1200);
const Duration kInkFade = Duration(milliseconds: 400);

/// Most points one pen stroke keeps (the host keeps as many).
const int _maxPoints = 4096;

/// One stroke of the shared whiteboard as this phone shows it.
class InkStroke {
  InkStroke({
    required this.strokeId,
    required this.participantId,
    required this.displayId,
    required this.style,
    required List<AnnotationPoint> points,
    this.endedAt,
  }) : points = List.of(points);

  final int strokeId;
  final int participantId;
  final int displayId;
  final AnnotationStyle style;

  /// Display-relative fractions. A pen keeps every sample; a shape keeps its first and
  /// its latest point.
  final List<AnnotationPoint> points;

  /// When the stroke ended, on the clock of the ink; null while it is drawn.
  Duration? endedAt;

  bool get isShape => style.tool == AnnotationTool.arrow || style.tool == AnnotationTool.rectangle;

  /// 1 while the stroke is drawn and for [AnnotationStyle.fadeAfter] after it, then down to
  /// 0 within [kInkFade]. A stroke without a fade stays until it is cleared. With [reduced]
  /// it goes at once when the fade would begin.
  double alphaAt(Duration now, {bool reduced = false}) {
    final ended = endedAt;
    final wait = style.fadeAfter;
    if (ended == null || wait == Duration.zero) return 1;
    final age = now - ended;
    if (age <= wait) return 1;
    if (reduced) return 0;
    return (1 - (age - wait).inMicroseconds / kInkFade.inMicroseconds).clamp(0.0, 1.0);
  }
}

/// The name that hangs by the tip of the pen of somebody who is drawing.
class InkAuthor {
  InkAuthor(this.participantId, this.strokeId);

  final int participantId;

  /// The stroke whose tip the name follows.
  int strokeId;

  /// When that stroke ended; null while it is drawn.
  Duration? endedAt;

  /// 1 while the stroke is drawn and for [kInkNameHold] after it, then down to 0 within
  /// [kInkFade] (at once when [reduced]).
  double alphaAt(Duration now, {bool reduced = false}) {
    final ended = endedAt;
    if (ended == null) return 1;
    final age = now - ended;
    if (age <= kInkNameHold) return 1;
    if (reduced) return 0;
    return (1 - (age - kInkNameHold).inMicroseconds / kInkFade.inMicroseconds).clamp(0.0, 1.0);
  }
}

/// The ink of everybody on the computer, for a session in which this phone only looks.
///
/// It starts from what the session shows now (so that the first frame already has the ink of
/// those who were there before), follows every change after that, and says which names to
/// hang by whose pen. Strokes fade by a clock of its own, so that tests can set the time.
class SessionInk extends ChangeNotifier {
  SessionInk(
    this.view, {
    this.collab,
    Duration Function()? clock,
    this.shownDisplay,
    this.canSee,
  }) : _clock = clock ?? collab?.clock ?? _wallClock() {
    _take(view.snapshot);
    _sub = view.updates.listen(_onUpdate);
  }

  /// The ink of [session], or null when it has none to show.
  static SessionInk? of(
    RemoteSession session, {
    SessionCollab? collab,
    Duration Function()? clock,
    int? Function()? shownDisplay,
    bool Function()? canSee,
  }) {
    final view = session.sharedAnnotations;
    if (view == null) return null;
    return SessionInk(
      view,
      collab: collab,
      clock: clock,
      shownDisplay: shownDisplay,
      canSee: canSee,
    );
  }

  static Duration Function() _wallClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final SharedAnnotationView view;

  /// For the names of authors, and the note when somebody wipes the ink.
  final SessionCollab? collab;
  final Duration Function() _clock;

  /// The display that is on screen; null while that is not known.
  final int? Function()? shownDisplay;

  /// The ink is on screen at all (not while a window is shown, where it has no place).
  final bool Function()? canSee;

  late final StreamSubscription<SharedAnnotationUpdate> _sub;
  final Map<int, InkStroke> _strokes = {};
  final Map<int, InkAuthor> _authors = {};
  bool _disposed = false;

  /// People who asked for less motion see names and strokes go without fading.
  bool reducedMotion = false;

  Duration get now => _clock();

  /// In the order they were started, which is the order they are drawn in.
  Iterable<InkStroke> get strokes => _strokes.values;

  /// The names to show, one per person.
  Iterable<InkAuthor> get authors => _authors.values;

  InkStroke? strokeOf(InkAuthor author) => _strokes[author.strokeId];

  bool get isEmpty => _strokes.isEmpty;

  /// Whether something changes with time: a stroke that is going to fade, a name that is
  /// about to go. The overlay asks for frames only while it does.
  bool get animating =>
      _strokes.values.any((s) => s.endedAt != null && s.style.fadeAfter > Duration.zero) ||
      _authors.values.any((a) => a.endedAt != null);

  // The snapshot -------------------------------------------------------------

  void _take(List<SharedAnnotationStroke> strokes) {
    _strokes.clear();
    _authors.clear();
    final wall = DateTime.now();
    final at = now;
    for (final stroke in strokes) {
      if (stroke.style.tool == AnnotationTool.eraser) continue;
      final ended = stroke.endedAt;
      _strokes[stroke.strokeId] = InkStroke(
        strokeId: stroke.strokeId,
        participantId: stroke.participantId,
        displayId: stroke.displayId,
        style: stroke.style,
        points: stroke.points,
        // The session stamps the end by the wall clock; the age carries over to ours.
        endedAt: ended == null ? null : at - _nonNegative(wall.difference(ended)),
      );
    }
  }

  static Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;

  // Changes ------------------------------------------------------------------

  void _onUpdate(SharedAnnotationUpdate update) {
    switch (update) {
      case SharedAnnotationSnapshot(:final strokes):
        _take(strokes);
      case SharedAnnotationStart(:final stroke):
        _start(stroke);
      case SharedAnnotationPoints(:final strokeId, :final points):
        _extend(strokeId, points);
      case SharedAnnotationEnd(:final strokeId):
        _end(strokeId);
      case SharedAnnotationClear(:final participantId, :final all):
        if (all) _noteWiped(participantId);
        _strokes.removeWhere((_, stroke) => all || stroke.participantId == participantId);
        _authors.removeWhere((_, author) => !_strokes.containsKey(author.strokeId));
      case SharedAnnotationRemoved(:final strokeIds):
        strokeIds.forEach(_strokes.remove);
        _authors.removeWhere((_, author) => !_strokes.containsKey(author.strokeId));
    }
    _changed();
  }

  void _start(SharedAnnotationStroke stroke) {
    // An eraser leaves nothing behind.
    if (stroke.style.tool == AnnotationTool.eraser) return;
    final at = now;
    _strokes.removeWhere(
      (_, old) => old.endedAt != null && old.alphaAt(at, reduced: reducedMotion) <= 0,
    );
    _strokes[stroke.strokeId] = InkStroke(
      strokeId: stroke.strokeId,
      participantId: stroke.participantId,
      displayId: stroke.displayId,
      style: stroke.style,
      points: stroke.points,
    );
    _hangName(stroke.participantId, stroke.strokeId);
  }

  void _extend(int strokeId, List<AnnotationPoint> points) {
    final stroke = _strokes[strokeId];
    if (stroke == null || points.isEmpty) return;
    if (stroke.isShape) {
      final first = stroke.points.first;
      stroke.points
        ..clear()
        ..addAll([first, points.last]);
    } else {
      stroke.points.addAll(points.take(_maxPoints - stroke.points.length));
    }
    // A stroke that grows is being drawn, whether or not its start was seen here.
    if (stroke.endedAt == null) _hangName(stroke.participantId, strokeId);
  }

  void _end(int strokeId) {
    final stroke = _strokes[strokeId];
    if (stroke == null) return;
    final at = now;
    stroke.endedAt = at;
    final author = _authors[stroke.participantId];
    if (author != null && author.strokeId == strokeId) author.endedAt = at;
  }

  /// Hangs the name of [participantId] by the tip of [strokeId]. Not for this phone's own
  /// ink (there is no use in telling people their own name), and not where nobody can say
  /// who a participant is.
  void _hangName(int participantId, int strokeId) {
    final collab = this.collab;
    if (collab == null || participantId == collab.selfId) return;
    final author = _authors[participantId];
    if (author != null && author.strokeId == strokeId) return;
    _authors[participantId] = InkAuthor(participantId, strokeId);
  }

  /// Somebody wiped everything: said once, and only if there was ink to see.
  void _noteWiped(int participantId) {
    final collab = this.collab;
    if (collab == null || participantId == collab.selfId) return;
    final who = collab.person(participantId);
    if (who == null || !hasVisibleInk) return;
    collab.noteInkCleared(who);
  }

  /// Whether any ink is on screen right now: on the display that is shown, and not yet faded.
  bool get hasVisibleInk {
    if (!(canSee?.call() ?? true)) return false;
    final display = shownDisplay?.call();
    if (display == null) return false;
    final at = now;
    return _strokes.values.any(
      (s) => s.displayId == display && s.alphaAt(at, reduced: reducedMotion) > 0,
    );
  }

  /// Forgets what has faded and says that the picture changed while it does. Called once per
  /// frame while [animating].
  void advance() {
    final at = now;
    var changed = false;
    _strokes.removeWhere((_, stroke) {
      final gone = stroke.endedAt != null && stroke.alphaAt(at, reduced: reducedMotion) <= 0;
      changed |= gone;
      return gone;
    });
    _authors.removeWhere((_, author) {
      final gone =
          !_strokes.containsKey(author.strokeId) || author.alphaAt(at, reduced: reducedMotion) <= 0;
      changed |= gone;
      return gone;
    });
    final fading =
        _strokes.values.any((s) => s.endedAt != null && s.alphaAt(at) < 1) ||
        _authors.values.any((a) => a.alphaAt(at) < 1);
    if (changed || fading) _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
