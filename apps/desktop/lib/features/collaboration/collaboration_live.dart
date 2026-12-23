import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'follow_live.dart';
import 'participant_style.dart';

/// Where another participant's pointer was last seen, and when.
class PointerTrack {
  PointerTrack(this.participantId, this.point, this.movedAt);

  final int participantId;
  CollaborationPoint point;

  /// When the pointer last moved, on the clock of [CollaborationLive].
  Duration movedAt;
}

/// What a short notice over the picture is about.
enum CollabToastKind { joined, left, sharedAction, rejected, inkCleared, followSwitched }

/// One short notice: people coming and going, something done to the whole
/// computer, a request that was turned down, the picture following somebody.
@immutable
class CollabToast {
  const CollabToast(this.serial, this.kind, this.people, {this.action, this.number});

  /// Distinguishes notices that say the same.
  final int serial;
  final CollabToastKind kind;

  /// Whom it is about, in the order they came.
  final List<CollaborationParticipant> people;
  final CollaborationSharedAction? action;

  /// The place in the list of displays (from one) of the display the picture
  /// followed somebody to.
  final int? number;
}

/// Why a click or key did not reach the computer: somebody else is operating.
@immutable
class BlockedHint {
  const BlockedHint({required this.operator, required this.locked, required this.requested});

  /// Whoever holds control, or the person at the computer.
  final CollaborationParticipant operator;

  /// The operator locked control: only a request gets it.
  final bool locked;

  /// This viewer has already asked for it.
  final bool requested;

  /// Two hints with the same key say the same thing and are not shown again.
  String get key => '${operator.id}:${locked ? 'locked' : 'busy'}:${requested ? 'asked' : 'open'}';
}

/// The collaboration of one session as the controller sees it: who is there
/// and who is operating, the pointers of the others, and the short notices
/// that come with people coming and going and with control changing hands.
///
/// It lives as long as the session, not the page, so that moving the tab to
/// another window keeps what is on screen. Everything a view shows is derived
/// here; the host decides, this only presents.
class CollaborationLive extends ChangeNotifier {
  CollaborationLive._(this.session, this.access, Duration Function()? clock)
    : _clock = clock ?? _stopwatchClock(),
      _state = access.state {
    use = DesktopUseNotice(_clock)..update(_state, matched: _matched);
    _subs = [
      access.changes.listen(_onState),
      access.pointers.listen(_onPointer),
      access.notices.listen(_onNotice),
      access.signals.listen(_onSignal),
      session.displays.listen(_onDisplays),
      session.state.listen(_onSession),
    ];
    _syncRequests(notify: false);
    follow.reevaluate();
  }

  static final Expando<CollaborationLive> _all = Expando('CollaborationLive');

  /// The collaboration of [session], made on first use; null for a session that
  /// has none. [clock] is for tests: the time pointers use to fade.
  static CollaborationLive? of(RemoteSession session, {Duration Function()? clock}) {
    final existing = _all[session];
    if (existing != null) return existing;
    final access = session.collaboration;
    if (access == null) return null;
    return _all[session] = CollaborationLive._(session, access, clock);
  }

  static Duration Function() _stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// How long a short notice stays.
  static const Duration toastTime = Duration(seconds: 3);

  /// People who come or go within this time are told about together.
  static const Duration mergeTime = Duration(milliseconds: 700);

  /// How long the notice about a blocked click stays, unless it is repeated.
  static const Duration hintTime = Duration(seconds: 5);

  /// How long the card of a request for control stays.
  static const Duration requestTime = Duration(seconds: 30);

  /// A pointer that has not moved for this long starts to fade...
  static const Duration pointerIdle = Duration(seconds: 3);

  /// ... and is gone after this much more.
  static const Duration pointerFade = Duration(milliseconds: 450);

  /// How long a signal's ripple lasts.
  static const Duration signalTime = Duration(milliseconds: 800);

  /// The most pointer positions of this viewer that are sent in a second.
  static const Duration _pointerInterval = Duration(milliseconds: 33);

  /// The most short notices up at once.
  static const int _maxToasts = 3;

  final RemoteSession session;
  final SessionCollaborationAccess access;
  final Duration Function() _clock;
  late final List<StreamSubscription<Object?>> _subs;
  CollaborationState _state;
  bool _ended = false;
  bool _busy = false;

  // Pointers ---------------------------------------------------------------------

  final Map<int, PointerTrack> _tracks = {};

  /// Tells the views that draw pointers that one moved, appeared or went. It is
  /// a notifier of its own: pointers move thirty times a second and nothing
  /// else has to be rebuilt for it.
  final PointerNotifier pointerChanges = PointerNotifier();

  final Map<int, Duration> _signalAt = {};
  Duration? _lastSent;

  // Short notices ---------------------------------------------------------------

  final List<CollabToast> _toasts = [];
  final Map<int, Timer> _toastTimers = {};
  final List<CollaborationParticipant> _joined = [];
  final List<CollaborationParticipant> _left = [];
  Timer? _mergeTimer;
  int _serial = 0;

  BlockedHint? _hint;
  Timer? _hintTimer;

  final List<int> _cards = [];
  final Set<int> _dismissed = {};
  final Map<int, Timer> _cardTimers = {};

  /// Whether the picture goes where the operator goes, and the pause of that
  /// when the viewer takes the picture into their own hands.
  late final FollowLive follow = FollowLive(this);

  // What the views ask -----------------------------------------------------------

  CollaborationState get state => _state;

  /// The negotiated feature is on and this viewer is on the roster.
  bool get enabled => !_ended && _state.supported && _state.selfId != null;

  /// Several people are connected; the interface of collaboration is shown.
  bool get multi => enabled && _state.multi;

  /// This viewer is the one whose input reaches the computer.
  bool get iHold => enabled && _state.iHold;

  /// This viewer's input is not what the computer follows: somebody else (or
  /// nobody) is operating while several people are connected.
  bool get spectating => multi && !iHold;

  /// Control-changing features are for whoever operates while several people
  /// are connected.
  bool get restricted => spectating;

  /// An action is on its way to the computer.
  bool get busy => _busy;

  /// This viewer asked the current holder for control and waits for the answer.
  bool get waiting => _state.iRequested;

  /// The pointers of the others, with the clock they are timed by.
  Iterable<PointerTrack> get pointers => _tracks.values;

  Duration now() => _clock();

  List<CollabToast> get toasts => List.unmodifiable(_toasts);

  BlockedHint? get hint => _hint;

  /// The people asking this viewer for control, whose card is up.
  List<CollaborationParticipant> get requestCards => [
    for (final id in _cards) ?_state.byId(id),
  ];

  /// The signals people make with a click, as the computer relays them.
  Stream<CollaborationPointer> get signals => access.signals;

  /// The card about others who were already using the computer when this viewer connected.
  late final DesktopUseNotice use;

  /// The computer has the size of another viewer's window.
  bool get _matched {
    final mine = session.displayAccess?.matchWindow?.matchWindowState.display?.id;
    return session.currentDisplays.any(
      (d) => d.kind == RemoteDisplayKind.windowMatch && d.id != mine,
    );
  }

  void _onDisplays(List<RemoteDisplay> _) {
    if (_ended) return;
    final open = use.open;
    use.update(_state, matched: _matched);
    if (use.open != open) notifyListeners();
  }

  /// Leaves the others alone.
  void dismissUse() {
    use.dismiss();
    notifyListeners();
  }

  /// Whether a notice is up that takes room under the toolbar.
  bool get cardsShown => requestCards.isNotEmpty;

  // Roster and control ----------------------------------------------------------

  void _onState(CollaborationState next) {
    if (_ended) return;
    final before = _state;
    _state = next;
    follow.stateChanged();
    // A snapshot that differs only in what no view shows (an older computer sends
    // one with every cursor sample) does not rebuild the interface.
    if (_sameState(before, next)) return;
    use.update(next, matched: _matched);
    // Pointers of people who are gone, or of a desktop that was replaced.
    final known = {for (final p in next.participants) p.id};
    final dropped = _tracks.keys.where((id) => !known.contains(id)).toList();
    for (final id in dropped) {
      _tracks.remove(id);
    }
    if (dropped.isNotEmpty) pointerChanges.changed();
    final hint = _hint;
    if (hint != null && (next.iHold || next.holderId != hint.operator.id || !next.multi)) {
      _clearHint();
    }
    _syncRequests(notify: false);
    if (before.iHold != next.iHold && next.iHold) _clearHint();
    notifyListeners();
  }

  /// [a] and [b] say the same of everything the interface shows.
  static bool _sameState(CollaborationState a, CollaborationState b) {
    if (a.supported != b.supported ||
        a.selfId != b.selfId ||
        a.mode != b.mode ||
        a.holderId != b.holderId ||
        a.holderDisplayId != b.holderDisplayId ||
        a.since != b.since ||
        a.followOperator != b.followOperator ||
        a.voiceActive != b.voiceActive ||
        a.canDisconnectOthers != b.canDisconnectOthers ||
        a.disconnectSupported != b.disconnectSupported ||
        !listEquals(a.requestingIds, b.requestingIds) ||
        a.participants.length != b.participants.length) {
      return false;
    }
    for (var i = 0; i < a.participants.length; i++) {
      final p = a.participants[i];
      final q = b.participants[i];
      if (p.id != q.id ||
          p.displayName != q.displayName ||
          p.platform != q.platform ||
          p.colorIndex != q.colorIndex ||
          p.kind != q.kind ||
          p.canInput != q.canInput ||
          p.speaking != q.speaking ||
          p.inVoice != q.inVoice ||
          p.voiceMuted != q.voiceMuted ||
          p.voiceMutedByHost != q.voiceMutedByHost ||
          p.matchingWindow != q.matchingWindow ||
          !listEquals(p.remoteApps, q.remoteApps)) {
        return false;
      }
    }
    return true;
  }

  /// Keeps one card for every request that is waiting for this viewer, while
  /// this viewer is the one who can answer.
  void _syncRequests({required bool notify}) {
    final wanted = _state.iHold && enabled ? _state.requestingIds : const <int>[];
    for (final id in wanted) {
      if (_cards.contains(id) || _dismissed.contains(id)) continue;
      _cards.add(id);
      _cardTimers[id] = Timer(requestTime, () => _dismissCard(id));
    }
    for (final id in _cards.toList()) {
      if (!wanted.contains(id)) _removeCard(id);
    }
    _dismissed.removeWhere((id) => !wanted.contains(id));
    if (notify) notifyListeners();
  }

  void _dismissCard(int id) {
    _dismissed.add(id);
    _removeCard(id);
    notifyListeners();
  }

  void _removeCard(int id) {
    _cards.remove(id);
    _cardTimers.remove(id)?.cancel();
  }

  void _onPointer(CollaborationPointer pointer) {
    if (_ended || pointer.participantId == _state.selfId) return;
    final point = pointer.point;
    if (point == null) {
      if (_tracks.remove(pointer.participantId) != null) pointerChanges.changed();
      return;
    }
    if (_state.byId(pointer.participantId) == null) return;
    final track = _tracks[pointer.participantId];
    if (track == null) {
      _tracks[pointer.participantId] = PointerTrack(pointer.participantId, point, _clock());
    } else {
      track
        ..point = point
        ..movedAt = _clock();
    }
    pointerChanges.changed();
  }

  void _onSignal(CollaborationPointer signal) {
    if (_ended) return;
    _signalAt[signal.participantId] = _clock();
    pointerChanges.changed();
  }

  /// [participantId] has made a signal whose ripple is still going: its name is
  /// on the ripple, so the pointer does not say it twice.
  bool isSignalling(int participantId) {
    final at = _signalAt[participantId];
    return at != null && _clock() - at < signalTime;
  }

  void _onNotice(CollaborationNotice notice) {
    if (_ended) return;
    final person = notice.participant;
    final mine = person.id == _state.selfId;
    switch (notice.kind) {
      case CollaborationNoticeKind.joined:
        if (!mine && person.kind != CollaborationParticipantKind.local) _queue(_joined, person);
      case CollaborationNoticeKind.left:
        if (!mine && person.kind != CollaborationParticipantKind.local) _queue(_left, person);
      case CollaborationNoticeKind.blocked:
        _onBlocked(person);
      case CollaborationNoticeKind.controlRequested:
        // The card follows the roster, which the host sends with it.
        break;
      case CollaborationNoticeKind.requestRejected:
        _toast(CollabToastKind.rejected, [person]);
      case CollaborationNoticeKind.sharedAction:
        if (!mine && notice.action != null) {
          _toast(CollabToastKind.sharedAction, [person], action: notice.action);
        }
    }
  }

  void _onSession(SessionState next) {
    if (next.kind != SessionStateKind.closed) return;
    _ended = true;
    follow.end();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _mergeTimer?.cancel();
    _hintTimer?.cancel();
    for (final timer in [..._toastTimers.values, ..._cardTimers.values]) {
      timer.cancel();
    }
    _toastTimers.clear();
    _cardTimers.clear();
    _toasts.clear();
    _cards.clear();
    _hint = null;
    use.dismiss();
    _tracks.clear();
    pointerChanges.changed();
    notifyListeners();
  }

  // Coming and going -----------------------------------------------------------

  void _queue(List<CollaborationParticipant> list, CollaborationParticipant person) {
    if (list.every((p) => p.id != person.id)) list.add(person);
    _mergeTimer ??= Timer(mergeTime, _flush);
  }

  /// Turns what happened within the merge time into one notice for those who
  /// came and one for those who left. Somebody who did both is not news.
  void _flush() {
    _mergeTimer = null;
    final both = {
      for (final p in _joined)
        if (_left.any((q) => q.id == p.id)) p.id,
    };
    final joined = [
      for (final p in _joined)
        if (!both.contains(p.id)) p,
    ];
    final left = [
      for (final p in _left)
        if (!both.contains(p.id)) p,
    ];
    _joined.clear();
    _left.clear();
    if (joined.isNotEmpty) _toast(CollabToastKind.joined, joined);
    if (left.isNotEmpty) _toast(CollabToastKind.left, left);
  }

  void _toast(
    CollabToastKind kind,
    List<CollaborationParticipant> people, {
    CollaborationSharedAction? action,
    int? number,
  }) {
    // A newer word of where the picture went replaces an older one.
    if (kind == CollabToastKind.followSwitched) {
      for (final old in _toasts.where((t) => t.kind == kind).toList()) {
        _toasts.remove(old);
        _toastTimers.remove(old.serial)?.cancel();
      }
    }
    final toast = CollabToast(
      ++_serial,
      kind,
      List.unmodifiable(people),
      action: action,
      number: number,
    );
    _toasts.add(toast);
    while (_toasts.length > _maxToasts) {
      final dropped = _toasts.removeAt(0);
      _toastTimers.remove(dropped.serial)?.cancel();
    }
    _toastTimers[toast.serial] = Timer(toastTime, () {
      _toastTimers.remove(toast.serial);
      _toasts.removeWhere((t) => t.serial == toast.serial);
      notifyListeners();
    });
    notifyListeners();
  }

  // A click that went nowhere ----------------------------------------------------

  void _onBlocked(CollaborationParticipant operator) {
    if (!multi || iHold) return;
    final next = BlockedHint(
      operator: operator,
      locked: _state.locked && _state.holderId == operator.id,
      requested: waiting,
    );
    final same = _hint?.key == next.key;
    _hintTimer?.cancel();
    _hintTimer = Timer(hintTime, () {
      _clearHint();
      notifyListeners();
    });
    // The same thing said again only keeps it up; it does not come in anew.
    if (same) return;
    _hint = next;
    notifyListeners();
  }

  void _clearHint() {
    _hintTimer?.cancel();
    _hintTimer = null;
    _hint = null;
  }

  // Actions ------------------------------------------------------------------------

  Future<bool> _run(Future<void> Function() action) async {
    if (_busy) return false;
    _busy = true;
    notifyListeners();
    try {
      await action();
      return true;
    } on Object {
      return false;
    } finally {
      _busy = false;
      if (!_ended) notifyListeners();
    }
  }

  /// Asks for control: taken at once while nobody holds it.
  Future<bool> requestControl() => _run(access.requestControl);

  Future<bool> giveBack() => _run(access.giveBackControl);

  Future<bool> setLocked(bool locked) => _run(() => access.setLocked(locked));

  /// Answers the request of [participantId], which only the holder can do.
  Future<bool> answer(int participantId, {required bool accept}) async {
    final ok = await _run(() => access.answerRequest(participantId, accept: accept));
    if (ok) _removeCard(participantId);
    return ok;
  }

  /// Takes the request back. The wait goes away when the computer says so, and
  /// not before: it follows the request.
  Future<bool> cancelRequest() => _run(access.cancelRequest);

  /// Ends the sessions of [people]. The buttons wait until they are gone, which is when
  /// their windows and displays are back.
  Future<bool> disconnect(List<CollaborationParticipant> people) => _run(() async {
    final ids = {for (final p in people) p.id};
    bool gone(CollaborationState state) => !state.participants.any((p) => ids.contains(p.id));
    for (final id in ids.where((id) => _state.byId(id) != null)) {
      await access.disconnectParticipant(id);
    }
    if (!gone(access.state)) {
      await access.changes.firstWhere(gone).timeout(const Duration(seconds: 10));
    }
  });

  /// Says that [person] cleared everything from the shared whiteboard.
  void announceInkCleared(CollaborationParticipant person) {
    if (!_ended) _toast(CollabToastKind.inkCleared, [person]);
  }

  /// Says that the picture followed [person] to the display at [number] in the
  /// list of displays, counted from one.
  void announceFollowSwitch(CollaborationParticipant person, int number) {
    if (!_ended) _toast(CollabToastKind.followSwitched, [person], number: number);
  }

  /// Dismisses the card of a request without answering it.
  void dismissCard(int id) => _dismissCard(id);

  /// Tells the others where this viewer's pointer is, for a picture that sends
  /// no input of its own. Sent at most thirty times a second.
  void sendPointer(CollaborationPoint point) {
    if (!multi) return;
    final now = _clock();
    final last = _lastSent;
    if (last != null && now - last < _pointerInterval) return;
    _lastSent = now;
    unawaited(access.movePointer(point).catchError((Object _) {}));
  }

  /// This viewer's pointer left the picture.
  void hidePointer() {
    if (!multi) return;
    _lastSent = null;
    unawaited(access.hidePointer().catchError((Object _) {}));
  }

  /// Makes a signal at [point], for a picture that sends no input of its own.
  void signal(CollaborationPoint point) {
    if (!multi) return;
    unawaited(access.signal(point).catchError((Object _) {}));
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _mergeTimer?.cancel();
    _hintTimer?.cancel();
    for (final timer in [..._toastTimers.values, ..._cardTimers.values]) {
      timer.cancel();
    }
    pointerChanges.dispose();
    follow.dispose();
    super.dispose();
  }
}

/// Tells the views that draw pointers that something moved.
class PointerNotifier extends ChangeNotifier {
  void changed() => notifyListeners();
}
