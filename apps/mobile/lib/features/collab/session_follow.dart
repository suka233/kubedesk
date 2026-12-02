import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../session/session_live.dart';
import '../session/touch_engine.dart';
import '../session/view_controller.dart';
import 'session_collab.dart';

/// What the row "Follow the operator" has to say.
enum FollowStatus {
  /// Following is switched off.
  off,

  /// This phone operates, so there is nobody to follow.
  mine,

  /// Nobody operates: the picture stays where it is.
  nobody,

  /// The person at the computer operates and the picture follows them.
  local,

  /// Another participant operates and the picture follows them.
  other,

  /// Following is on but the person moved the picture by hand.
  paused,
}

/// Makes the picture follow whoever operates the computer: it goes to the display the
/// operator's real cursor is on, and, while it is zoomed in, it keeps that cursor in view.
///
/// Following is the person's to switch off ([setPreference]); it is also paused, on this
/// phone only, while the person looks where they chose: after they picked a display
/// ([noteManualDisplay]) or moved or zoomed the picture with their fingers. Then nothing
/// moves until they resume ([resume]), or the operator is gone or is this phone.
///
/// Only the person's own changes pause it. What this object does to the picture is marked
/// so that it is not taken for the person's, and while a finger is on the picture the
/// picture is left alone.
class SessionFollow extends ChangeNotifier {
  SessionFollow({
    required this.collab,
    required this.session,
    required this.live,
    required this.view,
    required this.engine,
    required this.followsHere,
  }) {
    collab.addListener(_onCollab);
    collab.target.addListener(_onTarget);
    live.displays.addListener(_onDisplays);
    live.activeDisplay.addListener(_onDisplays);
    view.addListener(_onView);
    engine.addListener(_onEngine);
    _ticker = Ticker(_tick);
    _preference = collab.followOperator;
    _evaluateDisplay();
    _refresh();
  }

  final SessionCollab collab;
  final RemoteSession session;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;

  /// Whether the picture is one that can follow: not the window of the window workspace,
  /// whose positions are not those of a display.
  final bool Function() followsHere;

  /// The cursor has to stay on its display this long before the picture goes there, so that
  /// a cursor that only sweeps across another display does not make the picture jump.
  static const Duration stableFor = Duration(milliseconds: 400);

  /// How long the picture takes to close most of the gap to the cursor.
  static const Duration glide = Duration(milliseconds: 150);

  /// A zoomed-in picture moves when the cursor leaves the middle 70% of the view...
  static const double edgeMargin = 0.15;

  /// ...and then moves until the cursor is in the middle 56%.
  static const double settleMargin = 0.22;

  /// Whether fewer animations are asked for: the picture then does not glide.
  bool reduceMotion = false;

  /// Counts the switches of the picture to another display: the veil that fades the new
  /// picture in listens to it.
  final ValueNotifier<int> switched = ValueNotifier(0);

  late final Ticker _ticker;
  bool _preference = true;
  bool _paused = false;
  bool _disposed = false;

  Timer? _stable;
  int? _pendingDisplay;
  bool _switching = false;

  bool _selfMoving = false;
  bool _wasTouching = false;
  Duration? _lastTick;

  bool _lastNeedsResume = false;
  bool _lastPaused = false;

  // What there is to follow --------------------------------------------------

  /// Following is switched on.
  bool get preference => collab.followOperator;

  /// The person this phone would follow: whoever operates, unless that is this phone.
  CollaborationParticipant? get leader {
    if (!collab.multi) return null;
    final holder = collab.holder;
    return holder == null || holder.id == collab.selfId ? null : holder;
  }

  /// Following is on and somebody else operates.
  bool get _followable => preference && leader != null;

  /// The person moved the picture themselves and following waits for them.
  bool get paused => _paused && _followable;

  /// What the row of the list says.
  FollowStatus get status {
    if (!preference) return FollowStatus.off;
    if (collab.iAmHolder) return FollowStatus.mine;
    final who = leader;
    if (who == null) return FollowStatus.nobody;
    if (_paused) return FollowStatus.paused;
    return who.kind == CollaborationParticipantKind.local ? FollowStatus.local : FollowStatus.other;
  }

  bool get _enabled => !_disposed && collab.multi && preference && !_paused && followsHere();

  /// The display the operator's cursor is on, while the picture is to follow it. The computer
  /// has already counted the preference and who holds control into it.
  int? get _targetDisplay => _enabled ? collab.state.followTargetDisplayId : null;

  /// Where the operator's cursor is, while the picture is to follow it.
  CollaborationPoint? get _target => _targetDisplay == null ? null : collab.target.value;

  int? get _shownDisplay => live.currentDisplay?.id;

  /// Resuming would show something else: the operator is on another display, or, with the
  /// picture zoomed in, their cursor is out of view. Only then is the capsule worth showing.
  bool get needsResume => paused && _resumeWouldMove();

  bool _resumeWouldMove() {
    final display = collab.state.followTargetDisplayId;
    if (display == null || !followsHere()) return false;
    if (_shownDisplay != display) return live.displays.value.any((d) => d.id == display);
    final t = collab.target.value;
    if (t == null || t.displayId != display || !view.hasPicture || !view.isZoomed) return false;
    return !(Offset.zero & view.viewport).contains(view.toView(_remotePoint(t)));
  }

  // The person's choices -----------------------------------------------------

  /// Turns following on or off. Turning it off and on again also ends a pause.
  Future<void> setPreference(bool enabled) async {
    _paused = false;
    await collab.setFollowOperator(enabled);
    _refresh();
  }

  /// The person picked a display by hand.
  void noteManualDisplay() => _pause();

  /// Follows again: to the operator's display at once, and to their cursor.
  void resume() {
    if (!_paused) return;
    _paused = false;
    _refresh();
    _applyNow();
  }

  void _pause() {
    if (_paused || !_followable) return;
    _paused = true;
    _cancelPending();
    _stopGlide();
    _refresh();
  }

  // Events -------------------------------------------------------------------

  void _onCollab() {
    final now = collab.followOperator;
    final before = _preference;
    _preference = now;
    if (!_followable || now != before) _paused = false;
    if (now && !before) {
      _applyNow();
    } else {
      _evaluateDisplay();
      _evaluateViewport();
    }
    _refresh();
  }

  void _onTarget() {
    _evaluateViewport();
    _refresh();
  }

  void _onDisplays() {
    _evaluateDisplay();
    _evaluateViewport();
    _refresh();
  }

  void _onView() {
    // What this object does itself, and what the engine does to keep a cursor in view while
    // it follows the computer's pointer, is not the person's doing; a picture that is not
    // zoomed in has nothing to follow, so changes to it are not either.
    if (!_selfMoving && !engine.isFollowing && view.isZoomed) _pause();
    _refresh();
  }

  void _onEngine() {
    final touching = engine.isTouching;
    if (touching == _wasTouching) return;
    _wasTouching = touching;
    if (touching) {
      _stopGlide();
    } else {
      _evaluateViewport();
    }
  }

  // The display --------------------------------------------------------------

  void _cancelPending() {
    _stable?.cancel();
    _stable = null;
    _pendingDisplay = null;
  }

  void _evaluateDisplay() {
    final display = _targetDisplay;
    final shown = _shownDisplay;
    if (display == null ||
        shown == null ||
        display == shown ||
        !live.displays.value.any((d) => d.id == display)) {
      _cancelPending();
      return;
    }
    if (_switching || _pendingDisplay == display) return;
    _stable?.cancel();
    _pendingDisplay = display;
    _stable = Timer(stableFor, () => unawaited(_goTo(display)));
  }

  /// Switches the picture to [displayId] if the operator is still there.
  Future<void> _goTo(int displayId) async {
    _cancelPending();
    final who = leader;
    if (_switching || who == null || _targetDisplay != displayId) return;
    if (_shownDisplay == displayId) return;
    _switching = true;
    var done = false;
    try {
      await session.selectDisplay(displayId);
      done = true;
    } on Object {
      // The display went away or the session is closing: nothing to follow to.
    } finally {
      _switching = false;
    }
    if (_disposed) return;
    if (done) {
      final number = live.displays.value.indexWhere((d) => d.id == displayId);
      switched.value++;
      collab.noteFollowSwitched(who, number < 0 ? 1 : number + 1);
      // The new picture is laid out on the next frame; the cursor is placed in it then.
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) _snapToCursor();
      });
    }
    _evaluateDisplay();
    _refresh();
  }

  /// Everything that would have happened by itself, now (following was just resumed or
  /// switched on).
  void _applyNow() {
    final display = _targetDisplay;
    if (display == null) return;
    final shown = _shownDisplay;
    if (shown != null && shown != display && live.displays.value.any((d) => d.id == display)) {
      unawaited(_goTo(display));
    } else {
      _evaluateViewport(force: true);
    }
  }

  // The view -----------------------------------------------------------------

  Offset _remotePoint(CollaborationPoint t) => Offset(
    t.x.clamp(0.0, 1.0) * math.max(0, view.remote.width - 1),
    t.y.clamp(0.0, 1.0) * math.max(0, view.remote.height - 1),
  );

  /// How far the picture has to move, on each axis, to bring the cursor into the zone that
  /// leaves [trigger] of the view free on every side; it moves only to the zone that leaves
  /// [settle]. An axis on which the picture does not outgrow the view does not move.
  Offset _shift(CollaborationPoint t, {required double trigger, required double settle}) {
    if (!view.hasPicture || !view.isZoomed) return Offset.zero;
    final at = view.toView(_remotePoint(t));
    final port = view.viewport;
    final picture = view.picture;
    double axis(double v, double extent, double pictureExtent) {
      if (pictureExtent <= extent + 0.5) return 0;
      if (v >= extent * trigger && v <= extent * (1 - trigger)) return 0;
      final lo = extent * settle;
      final hi = extent * (1 - settle);
      if (v < lo) return lo - v;
      if (v > hi) return hi - v;
      return 0;
    }

    return Offset(
      axis(at.dx, port.width, picture.width),
      axis(at.dy, port.height, picture.height),
    );
  }

  void _evaluateViewport({bool force = false}) {
    final t = _target;
    if (t == null || _shownDisplay != t.displayId || engine.isTouching || !view.isZoomed) {
      _stopGlide();
      return;
    }
    if (_ticker.isActive) return;
    if (reduceMotion) {
      // No gliding: when the cursor leaves the comfortable part of the view the picture
      // goes there once, to put the cursor in the middle, and stays until it leaves again.
      _moveBy(_shift(t, trigger: edgeMargin, settle: 0.5));
      return;
    }
    final shift = _shift(t, trigger: force ? settleMargin : edgeMargin, settle: settleMargin);
    if (shift == Offset.zero) return;
    _lastTick = null;
    unawaited(_ticker.start());
  }

  void _tick(Duration elapsed) {
    final t = _target;
    if (t == null || engine.isTouching || _shownDisplay != t.displayId) {
      _stopGlide();
      return;
    }
    final last = _lastTick;
    _lastTick = elapsed;
    final dt = last == null ? 1 / 60 : (elapsed - last).inMicroseconds / 1e6;
    final shift = _shift(t, trigger: settleMargin, settle: settleMargin);
    if (shift == Offset.zero) {
      _stopGlide();
      return;
    }
    // Closes a fixed share of the gap each moment, so that it is quick when the cursor is
    // far and gentle when it is near, whatever the frame rate.
    final share = 1 - math.exp(-dt / (glide.inMicroseconds / 1e6));
    final step = shift.distance < 0.5 ? shift : shift * share;
    final moved = _moveBy(step);
    if (moved.distance < 0.01 || shift.distance < 0.5) _stopGlide();
  }

  void _stopGlide() {
    if (_ticker.isActive) _ticker.stop();
  }

  /// Puts the cursor of the operator in the middle of the view at once, when the picture is
  /// zoomed in and the cursor is not in the comfortable part of it: the picture has just
  /// changed display.
  void _snapToCursor() {
    final t = _target;
    if (t == null || _shownDisplay != t.displayId || engine.isTouching || !view.isZoomed) return;
    _moveBy(_shift(t, trigger: edgeMargin, settle: 0.5));
  }

  Offset _moveBy(Offset delta) {
    if (delta == Offset.zero) return Offset.zero;
    _selfMoving = true;
    try {
      return view.panBy(delta);
    } finally {
      _selfMoving = false;
    }
  }

  /// Tells the parts that show the pause when what they show changed.
  void _refresh() {
    if (_disposed) return;
    final needs = needsResume;
    final paused = this.paused;
    if (needs == _lastNeedsResume && paused == _lastPaused) return;
    _lastNeedsResume = needs;
    _lastPaused = paused;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stable?.cancel();
    collab.removeListener(_onCollab);
    collab.target.removeListener(_onTarget);
    live.displays.removeListener(_onDisplays);
    live.activeDisplay.removeListener(_onDisplays);
    view.removeListener(_onView);
    engine.removeListener(_onEngine);
    if (_ticker.isActive) _ticker.stop();
    _ticker.dispose();
    switched.dispose();
    super.dispose();
  }
}
