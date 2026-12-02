import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../collaboration/collaboration_live.dart';
import '../collaboration/participant_style.dart';
import 'annotation_live.dart';
import 'ink.dart';

/// The marks other people made on the shared whiteboard, as this viewer sees
/// them.
///
/// It follows the other computer's rules like [InkBoard] does (a shape keeps its
/// two ends, a mark fades once its delay has run out), but several marks can be
/// under way at the same time, one for each person. A mark whose display is not
/// known yet waits instead of being drawn in the wrong place.
class SharedInkBoard implements InkSource {
  SharedInkBoard({Duration Function()? clock}) : _clock = clock ?? _defaultClock;

  static final Stopwatch _watch = Stopwatch()..start();
  static Duration _defaultClock() => _watch.elapsed;

  final Duration Function() _clock;
  final List<InkStroke> _settled = [];
  final Map<int, InkStroke> _live = {};
  final Map<int, SharedAnnotationStroke> _waiting = {};
  List<RemoteDisplay> _displays = const [];

  @override
  final InkSignal settledChanges = InkSignal();
  @override
  final InkSignal liveChanges = InkSignal();

  @override
  Duration get now => _clock();

  @override
  List<InkStroke> get settled => List.unmodifiable(_settled);

  @override
  List<InkStroke> get lives => List.unmodifiable(_live.values);

  /// There is a mark on the board, or one waiting for its display.
  bool get hasInk => _settled.isNotEmpty || _live.isNotEmpty || _waiting.isNotEmpty;

  @override
  bool get fading => _settled.any((s) => s.endedAt != null && s.style.fadeAfter > Duration.zero);

  @override
  double opacityOf(InkStroke stroke) => inkOpacity(stroke, now);

  /// The display the mark [strokeId] is on, if the board knows it.
  int? displayOf(int strokeId) =>
      _live[strokeId]?.display.id ??
      _settled.where((s) => s.id == strokeId).firstOrNull?.display.id ??
      _waiting[strokeId]?.displayId;

  // What the other computer says ------------------------------------------------

  /// Learns the displays the marks lie on. Marks that were waiting for theirs
  /// are drawn now; those of a display that is gone or has another size go, as
  /// they do on the other computer.
  void bindDisplays(List<RemoteDisplay> displays) {
    _displays = displays;
    if (displays.isEmpty) return;
    bool same(RemoteDisplay old) => displays.any(
      (d) =>
          d.id == old.id && d.width == old.width && d.height == old.height && d.scale == old.scale,
    );
    final before = _settled.length;
    _settled.removeWhere((s) => !same(s.display));
    final liveBefore = _live.length;
    _live.removeWhere((_, s) => !same(s.display));
    final ready = [
      for (final raw in _waiting.values)
        if (displays.any((d) => d.id == raw.displayId)) raw,
    ];
    _waiting.removeWhere((_, raw) => !displays.any((d) => d.id == raw.displayId));
    for (final raw in ready) {
      _waiting.remove(raw.strokeId);
      _add(raw);
    }
    if (_settled.length != before || ready.isNotEmpty) settledChanges.ping();
    if (_live.length != liveBefore || ready.isNotEmpty) liveChanges.ping();
  }

  /// Replaces everything with what the other computer says is on the whiteboard.
  /// Marks of [skip] are left out.
  void replaceAll(Iterable<SharedAnnotationStroke> strokes, {int? skip}) {
    _settled.clear();
    _live.clear();
    _waiting.clear();
    for (final stroke in strokes) {
      if (stroke.participantId != skip) _add(stroke);
    }
    settledChanges.ping();
    liveChanges.ping();
  }

  void start(SharedAnnotationStroke stroke) {
    _add(stroke);
    liveChanges.ping();
    if (stroke.endedAt != null) settledChanges.ping();
  }

  /// More samples of a mark under way. False when there is no such mark.
  bool extend(int strokeId, List<AnnotationPoint> points) {
    final stroke = _live[strokeId];
    if (stroke != null) {
      for (final p in points) {
        if (!stroke.isShape && stroke.points.length >= kMaxInkPoints) break;
        stroke.addSample(Offset(p.x, p.y));
      }
      liveChanges.ping();
      return true;
    }
    final raw = _waiting[strokeId];
    if (raw == null) return false;
    _waiting[strokeId] = SharedAnnotationStroke(
      strokeId: raw.strokeId,
      participantId: raw.participantId,
      displayId: raw.displayId,
      style: raw.style,
      points: [...raw.points, ...points],
    );
    return true;
  }

  void end(int strokeId) {
    final stroke = _live.remove(strokeId);
    if (stroke != null) {
      stroke.endedAt = now;
      _settled.add(stroke);
      liveChanges.ping();
      settledChanges.ping();
      return;
    }
    final raw = _waiting[strokeId];
    if (raw != null) {
      _waiting[strokeId] = SharedAnnotationStroke(
        strokeId: raw.strokeId,
        participantId: raw.participantId,
        displayId: raw.displayId,
        style: raw.style,
        points: raw.points,
        endedAt: DateTime.now(),
      );
    }
  }

  /// Takes away the marks of [participantId], or all of them.
  void clear({int? participantId}) {
    bool gone(InkStroke s) => participantId == null || s.participantId == participantId;
    final before = _settled.length + _live.length + _waiting.length;
    _settled.removeWhere(gone);
    _live.removeWhere((_, s) => gone(s));
    _waiting.removeWhere((_, s) => participantId == null || s.participantId == participantId);
    if (_settled.length + _live.length + _waiting.length != before) {
      settledChanges.ping();
      liveChanges.ping();
    }
  }

  void remove(Iterable<int> strokeIds) {
    final ids = strokeIds.toSet();
    final before = _settled.length + _live.length + _waiting.length;
    _settled.removeWhere((s) => ids.contains(s.id));
    _live.removeWhere((id, _) => ids.contains(id));
    _waiting.removeWhere((id, _) => ids.contains(id));
    if (_settled.length + _live.length + _waiting.length != before) {
      settledChanges.ping();
      liveChanges.ping();
    }
  }

  @override
  bool advance() {
    final before = _settled.length;
    _settled.removeWhere((s) => opacityOf(s) <= 0);
    final changed = _settled.length != before;
    if (changed || fading) settledChanges.ping();
    return changed;
  }

  void dispose() {
    settledChanges.dispose();
    liveChanges.dispose();
  }

  // Making marks -----------------------------------------------------------------

  void _add(SharedAnnotationStroke raw) {
    if (raw.style.tool == AnnotationTool.eraser || raw.points.isEmpty) return;
    final ended = raw.endedAt;
    if (ended != null && raw.style.fadeAfter > Duration.zero) {
      final age = DateTime.now().difference(ended);
      if (age >= raw.style.fadeAfter + kInkFade) return;
    }
    final display = _displays.where((d) => d.id == raw.displayId).firstOrNull;
    if (display == null) {
      // Not drawn wrongly now and moved later: it waits for the display.
      if (_displays.isEmpty) _waiting[raw.strokeId] = raw;
      return;
    }
    while (_settled.length + _live.length >= kMaxInkStrokes && _settled.isNotEmpty) {
      _settled.removeAt(0);
    }
    final first = raw.points.first;
    final stroke = InkStroke.shared(
      id: raw.strokeId,
      participantId: raw.participantId,
      display: display,
      style: raw.style,
      first: Offset(first.x, first.y),
    );
    for (final p in raw.points.skip(1)) {
      if (!stroke.isShape && stroke.points.length >= kMaxInkPoints) break;
      stroke.addSample(Offset(p.x, p.y));
    }
    if (ended == null) {
      _live[raw.strokeId] = stroke;
    } else {
      stroke.endedAt = now - DateTime.now().difference(ended);
      _settled.add(stroke);
    }
  }
}

/// Where somebody is drawing, or was a moment ago, for the name beside the mark.
class InkAuthor {
  InkAuthor(this.participantId, this.displayId, this.at);

  final int participantId;
  int displayId;

  /// The newest point of the mark, as fractions of the display.
  Offset at;

  /// When the mark ended, on the clock of [SharedInkLive]; null while it is drawn.
  Duration? endedAt;
}

/// Somebody took away marks: all of them, or only their own.
@immutable
class SharedInkClear {
  const SharedInkClear(this.participantId, {required this.all});

  final int participantId;
  final bool all;
}

/// The shared whiteboard of one session as the controller sees it: the marks of
/// the other people, and whose they are while they are drawn.
///
/// It lives as long as the session, not as long as the page, and it reads what is
/// on the whiteboard when it is made, so that a viewer who joins late sees the
/// marks from the first frame instead of after a flash. This viewer's own marks
/// are not kept here: [AnnotationLive] draws them at once.
class SharedInkLive extends ChangeNotifier {
  SharedInkLive._(this.session, this._view, Duration Function()? clock)
    : _clock = clock ?? _stopwatchClock(),
      board = SharedInkBoard(clock: clock) {
    board.bindDisplays(session.currentDisplays);
    _supported = _view.supported;
    board.replaceAll(_view.snapshot, skip: _selfId);
    _subs = [
      _view.updates.listen(_onUpdate),
      session.displays.listen(board.bindDisplays),
      session.state.listen(_onSession),
    ];
  }

  static final Expando<SharedInkLive> _all = Expando('SharedInkLive');

  /// The shared marks of [session], made on first use; null for a session that
  /// has no shared whiteboard. [clock] is for tests: the time the author names
  /// and the marks fade by.
  static SharedInkLive? of(RemoteSession session, {Duration Function()? clock}) {
    final existing = _all[session];
    if (existing != null) return existing;
    final view = session.sharedAnnotations;
    if (view == null) return null;
    return _all[session] = SharedInkLive._(session, view, clock);
  }

  static Duration Function() _stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// How long a name stays next to a mark that is finished...
  static const Duration nameStays = Duration(milliseconds: 1200);

  /// ... and how long it takes to fade after that.
  static const Duration nameFade = Duration(milliseconds: 400);

  final RemoteSession session;
  final SharedAnnotationView _view;
  final Duration Function() _clock;
  final SharedInkBoard board;
  late final List<StreamSubscription<Object?>> _subs;
  final Map<int, InkAuthor> _authors = {};
  final _cleared = StreamController<SharedInkClear>.broadcast();
  late bool _supported;
  bool _ended = false;

  /// Tells the layer that writes names that one moved, appeared or went.
  final InkSignal authorChanges = InkSignal();

  /// Somebody took away marks. Heard after the marks of the others are gone.
  Stream<SharedInkClear> get cleared => _cleared.stream;

  /// The other side takes a shared whiteboard.
  bool get supported => _supported;

  Duration now() => _clock();

  /// Whom to write a name for, for the marks drawn now or a moment ago.
  Iterable<InkAuthor> get authors => _authors.values;

  /// This viewer's own number among the people, whose marks are not kept here.
  int? get _selfId => session.collaboration?.state.selfId;

  void _onUpdate(SharedAnnotationUpdate update) {
    if (_ended) return;
    final mine = _selfId;
    switch (update) {
      case SharedAnnotationSnapshot(:final strokes):
        board.replaceAll(strokes, skip: mine);
        _forgetAuthors();
      case SharedAnnotationStart(:final stroke):
        if (stroke.participantId == mine) return;
        board.start(stroke);
        if (stroke.style.tool != AnnotationTool.eraser && stroke.points.isNotEmpty) {
          final last = stroke.points.last;
          _author(stroke.participantId, stroke.displayId, Offset(last.x, last.y));
        }
      case SharedAnnotationPoints(:final strokeId, :final participantId, :final points):
        if (participantId == mine || points.isEmpty) return;
        final display = board.displayOf(strokeId);
        if (!board.extend(strokeId, points) || display == null) return;
        _author(participantId, display, Offset(points.last.x, points.last.y));
      case SharedAnnotationEnd(:final strokeId, :final participantId):
        if (participantId == mine) return;
        board.end(strokeId);
        final author = _authors[participantId];
        if (author != null && author.endedAt == null) {
          author.endedAt = now();
          authorChanges.ping();
        }
      case SharedAnnotationClear(:final participantId, :final all):
        _onClear(participantId, all: all);
      case SharedAnnotationRemoved(:final strokeIds):
        board.remove(strokeIds);
    }
  }

  void _author(int participantId, int displayId, Offset at) {
    final author = _authors[participantId];
    if (author == null) {
      _authors[participantId] = InkAuthor(participantId, displayId, at);
    } else {
      author
        ..displayId = displayId
        ..at = at
        ..endedAt = null;
    }
    authorChanges.ping();
  }

  void _forgetAuthors() {
    if (_authors.isEmpty) return;
    _authors.clear();
    authorChanges.ping();
  }

  /// Drops names that have been shown long enough.
  void expireAuthors() {
    final now = _clock();
    final before = _authors.length;
    _authors.removeWhere((_, a) {
      final ended = a.endedAt;
      return ended != null && now - ended >= nameStays + nameFade;
    });
    if (_authors.length != before) authorChanges.ping();
  }

  void _onClear(int participantId, {required bool all}) {
    final mine = participantId == _selfId;
    // Whether the viewer lost marks they could see, before they are gone.
    final saw = board.hasInk || (AnnotationLive.existing(session)?.board.hasInk ?? false);
    board.clear(participantId: all ? null : participantId);
    if (all) {
      _forgetAuthors();
    } else if (_authors.remove(participantId) != null) {
      authorChanges.ping();
    }
    if (all && !mine && saw) {
      final person = session.collaboration?.state.byId(participantId);
      if (person != null) CollaborationLive.of(session)?.announceInkCleared(person);
    }
    _cleared.add(SharedInkClear(participantId, all: all));
    notifyListeners();
  }

  void _onSession(SessionState state) {
    if (state.kind != SessionStateKind.closed || _ended) return;
    _ended = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    board.clear();
    _forgetAuthors();
    notifyListeners();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_cleared.close());
    board.dispose();
    authorChanges.dispose();
    super.dispose();
  }
}
