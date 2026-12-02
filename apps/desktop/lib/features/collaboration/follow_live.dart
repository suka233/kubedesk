import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../session/session_assist.dart' show assistanceOf;
import '../session/session_displays.dart';
import '../session/session_streams.dart' show pickCurrentDisplay;
import 'collaboration_live.dart';
import 'participant_style.dart';

/// What following the operator is doing, as the roster says it.
enum FollowMode {
  /// The viewer switched following off.
  off,

  /// Somebody else operates, and the picture goes where their cursor goes.
  following,

  /// The person at the controlled computer operates, and the picture follows.
  followingLocal,

  /// Nobody operates: the picture stays where it is.
  idle,

  /// This viewer operates, so there is nobody to follow.
  mine,

  /// The viewer moved the picture themselves, so it stays where they left it.
  paused,
}

/// Following the operator, for one session: while somebody else operates, the
/// picture shows the display their real cursor is on, and when it is zoomed in,
/// the part of it the cursor is in.
///
/// Which display the operator is on comes with the roster, which changes rarely.
/// Where the cursor is on it comes as a stream of its own, up to thirty samples a
/// second, which only moves the zoomed-in view.
///
/// It decides; the views do what it says. It lives as long as the session, so
/// that moving the tab to another window keeps a pause and a switch under way.
/// Everything here is local to this viewer: nothing is sent to the computer
/// except the preference itself.
///
/// Following is [paused] when the viewer changes the picture by hand: they chose
/// another display, or moved the zoomed-in view. It stays paused until they
/// resume, or until there is nothing left to follow (they operate, nobody
/// does, the preference is off).
class FollowLive extends ChangeNotifier {
  FollowLive(this._collab) {
    final views = _views = SessionDisplayViews.of(_collab.session);
    views?.addListener(_onDisplays);
    _subs = [
      if (views != null) views.manualSwitches.listen((_) => pause()),
      _collab.session.displays.listen((_) => _onDisplays()),
      _collab.session.activeDisplayChanges.listen((_) => _onDisplays()),
      _collab.access.holderPositions.listen(_onSample),
      if (assistanceOf(_collab.session) case final assistance?)
        assistance.permissionChanges.listen(_onGrants),
    ];
    _viewGranted = _grantsView();
    _sample = _viewGranted ? _collab.access.holderPosition : null;
    _holderSeen = _collab.state.holderId;
    // What the views that move the picture start from; they read it when they are built.
    _cursor = cursor;
    _goes = active;
  }

  /// How long the display the operator is on has to stay the same before the
  /// picture goes there: a cursor that only passes over it does not count.
  static const Duration settleTime = Duration(milliseconds: 400);

  /// How long a switch of display that this made is remembered, so that the
  /// views can show it as a following one and not as one the viewer made.
  static const Duration _rememberTime = Duration(seconds: 2);

  final CollaborationLive _collab;
  late final SessionDisplayViews? _views;
  late final List<StreamSubscription<Object?>> _subs;

  bool _paused = false;
  bool _ended = false;
  Timer? _settle;
  int? _settleDisplay;
  bool _switching = false;

  // The display this switched to last, for a short while after.
  int? _followedTo;
  Timer? _followedTimer;

  // A display that could not be switched to is not tried again until something
  // changes.
  int? _failedDisplay;

  // The latest sample of the operator's cursor, as it came. It is only trusted
  // while it is on the display that the roster says the operator is on.
  CollaborationPoint? _sample;

  // Whose cursor the sample is: it goes with them. And whether this viewer may see the computer at
  // all, which the sample is not worth keeping without.
  int? _holderSeen;
  bool _viewGranted = true;

  // What the views that move the picture were last told.
  CollaborationPoint? _cursor;
  bool _goes = false;
  bool _hidesCursor = false;

  // What the listeners were last told.
  FollowMode _shownMode = FollowMode.off;
  bool _offered = false;

  /// Tells the views that move the picture that the display or the position
  /// to follow changed.
  final FollowTargetNotifier targetChanges = FollowTargetNotifier();

  // What the views ask -----------------------------------------------------------

  CollaborationState get _state => _collab.state;

  /// The viewer's preference.
  bool get preference => _state.followOperator;

  /// Somebody else is operating while several people are connected, and the
  /// viewer wants to follow them: there is somebody to follow.
  bool get _hasOperator => _collab.multi && preference && !_state.iHold && _state.holder != null;

  /// Whoever is followed, or would be if following were not paused.
  CollaborationParticipant? get operator => _hasOperator ? _state.holder : null;

  /// The viewer moved the picture themselves while somebody operated.
  bool get paused => _paused && _hasOperator;

  /// The picture goes where the operator goes.
  bool get active => _hasOperator && !_paused;

  /// The display the operator is on, while there is somebody to follow.
  int? get _operatorDisplay => _hasOperator ? _state.followTargetDisplayId : null;

  /// Where to go: the real cursor of the operator, while following is in
  /// effect.
  CollaborationPoint? get target => active ? cursor : null;

  /// Where the operator's real cursor is, whether or not following is paused.
  /// Null until the first sample of it came.
  CollaborationPoint? get cursor {
    final sample = _sample;
    return sample != null && sample.displayId == _operatorDisplay ? sample : null;
  }

  FollowMode get mode {
    if (!preference) return FollowMode.off;
    if (_state.iHold) return FollowMode.mine;
    final holder = _state.holder;
    if (holder == null) return FollowMode.idle;
    if (_paused) return FollowMode.paused;
    return holder.kind == CollaborationParticipantKind.local
        ? FollowMode.followingLocal
        : FollowMode.following;
  }

  /// The display the picture shows right now.
  int? get shownDisplay =>
      pickCurrentDisplay(_collab.session.currentDisplays, _collab.session.activeDisplayId)?.id;

  /// Resuming would change what the viewer sees: the operator is on another
  /// display, or, with the picture zoomed in, out of the part that is shown.
  /// Following that is paused is only worth offering back then.
  bool get offersResume {
    if (!paused) return false;
    final display = _operatorDisplay;
    if (display == null) return false;
    final views = _views;
    final elsewhere =
        views != null &&
        views.followable &&
        shownDisplay != display &&
        _collab.session.currentDisplays.any((d) => d.id == display);
    return elsewhere || (_hidesCursor && shownDisplay == display);
  }

  /// The picture was changed to [displayId] by following, a moment ago.
  bool switchedTo(int displayId) => _followedTo == displayId;

  // What the views tell ----------------------------------------------------------

  /// The zoomed-in view does not show the operator's cursor.
  void reportCursorHidden(bool hidden) {
    if (_hidesCursor == hidden) return;
    _hidesCursor = hidden;
    _publish();
  }

  /// The viewer changed the picture by hand: another display, or the part of it
  /// that is shown. Nothing happens when there was nothing followed.
  void pause() {
    if (_paused || !_hasOperator) return;
    _paused = true;
    _cancelSettle();
    _syncTarget();
    _publish();
  }

  /// Follows again, from where the operator is now.
  void resume() {
    if (!_paused) return;
    _paused = false;
    _failedDisplay = null;
    _hidesCursor = false;
    _syncTarget(force: true);
    _publish();
    _evaluate(immediately: true);
  }

  /// Switches the preference. False when the computer did not take it.
  Future<bool> setEnabled(bool on) async {
    try {
      await _collab.access.setFollowOperator(on);
      return true;
    } on Object {
      return false;
    }
  }

  /// Looks again at whether the picture is where it should be: when the tab
  /// of the session is built, which the display views cannot tell.
  void reevaluate() => _evaluate();

  // What the collaboration tells ------------------------------------------------

  /// The roster changed. [_collab] has taken it in.
  void stateChanged() {
    if (_ended) return;
    // The cursor that was reported is the last operator's: with somebody else operating, or
    // nobody, it is no longer where anybody is. The next sample brings the new place.
    if (_state.holderId != _holderSeen) {
      _holderSeen = _state.holderId;
      _sample = null;
    }
    // Nothing is left to follow: a pause ends with it.
    if (_paused && !_hasOperator) _paused = false;
    _syncTarget();
    _evaluate();
    _publish();
  }

  /// The operator's cursor moved, or went (null). Only the views that move the
  /// zoomed-in picture are told: nothing else depends on where it is.
  void _onSample(CollaborationPoint? point) {
    if (_ended || !_viewGranted) return;
    _sample = point;
    _syncTarget();
  }

  bool _grantsView() {
    final assistance = assistanceOf(_collab.session);
    return assistance == null || assistance.grantedPermissions.contains(SessionPermission.view);
  }

  /// This viewer lost the right to view the computer, or got it back: with it gone there is no
  /// cursor to follow, whatever the last sample said.
  void _onGrants(Set<SessionPermission> grants) {
    if (_ended) return;
    _viewGranted = grants.contains(SessionPermission.view);
    _sample = _viewGranted ? _collab.access.holderPosition : null;
    if (!_viewGranted) _cancelSettle();
    _syncTarget();
  }

  void end() {
    _ended = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _cancelSettle();
    _followedTimer?.cancel();
    _paused = false;
    _syncTarget();
    _publish();
  }

  /// Tells the views that move the picture, when where the operator is, or
  /// whether the picture goes there, changed.
  void _syncTarget({bool force = false}) {
    final point = cursor;
    final goes = active;
    final same =
        goes == _goes &&
        point?.displayId == _cursor?.displayId &&
        point?.x == _cursor?.x &&
        point?.y == _cursor?.y;
    if (same && !force) return;
    _cursor = point;
    _goes = goes;
    targetChanges.changed();
  }

  /// Tells the listeners when the way following stands, or whether resuming is
  /// worth offering, changed. The operator's cursor moving is not that.
  void _publish() {
    final mode = this.mode;
    final offered = offersResume;
    if (mode == _shownMode && offered == _offered) return;
    _shownMode = mode;
    _offered = offered;
    notifyListeners();
  }

  void _onDisplays() {
    if (_ended) return;
    _evaluate();
    _publish();
  }

  // Switching display -----------------------------------------------------------

  void _cancelSettle() {
    _settle?.cancel();
    _settle = null;
    _settleDisplay = null;
  }

  /// Starts the wait for the display of the operator to settle, or switches
  /// to it at once.
  void _evaluate({bool immediately = false}) {
    final views = _views;
    final display = active ? _operatorDisplay : null;
    if (display == null || views == null || !views.followable) {
      _cancelSettle();
      return;
    }
    if (shownDisplay == display) {
      _cancelSettle();
      _failedDisplay = null;
      return;
    }
    if (_failedDisplay == display || !_collab.session.currentDisplays.any((d) => d.id == display)) {
      _cancelSettle();
      return;
    }
    // One switch at a time; what it leaves is looked at when it is done.
    if (_switching) return;
    if (immediately) {
      _cancelSettle();
      unawaited(_switchTo(display));
      return;
    }
    if (_settleDisplay == display) return;
    _cancelSettle();
    _settleDisplay = display;
    _settle = Timer(settleTime, _settled);
  }

  void _settled() {
    final id = _settleDisplay;
    _cancelSettle();
    if (id == null || _ended || _switching) return;
    if ((active ? _operatorDisplay : null) != id || !(_views?.followable ?? false)) return;
    if (shownDisplay == id) return;
    unawaited(_switchTo(id));
  }

  Future<void> _switchTo(int displayId) async {
    final views = _views;
    final holder = _state.holder;
    if (views == null) return;
    _switching = true;
    _followedTo = displayId;
    _followedTimer?.cancel();
    _followedTimer = Timer(_rememberTime, () => _followedTo = null);
    try {
      await views.followMain(displayId);
      final number = _collab.session.currentDisplays.indexWhere((d) => d.id == displayId) + 1;
      if (holder != null && number > 0) _collab.announceFollowSwitch(holder, number);
    } on Object {
      _failedDisplay = displayId;
      _followedTo = null;
    } finally {
      _switching = false;
    }
    if (_ended) return;
    _evaluate();
    _publish();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _views?.removeListener(_onDisplays);
    _settle?.cancel();
    _followedTimer?.cancel();
    targetChanges.dispose();
    super.dispose();
  }
}

/// Tells the views that move the picture that what they are to follow changed.
/// A notifier of its own: the operator's cursor moves thirty times a second and
/// nothing else has to be rebuilt for it.
class FollowTargetNotifier extends ChangeNotifier {
  void changed() => notifyListeners();
}
