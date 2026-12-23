import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'collab_scene.dart';
import 'voice_marks.dart';

/// Who has the computer's mouse and keyboard, from this phone's point of view.
enum CollabControl {
  /// Nobody holds it: the next click on the picture takes it.
  idle,

  /// This phone does.
  mine,

  /// Another participant does, and a click from here only points.
  theirs,

  /// Another participant holds it and locked it: a click from here only points,
  /// and taking over takes their consent.
  theirsLocked,

  /// The person at the computer is using it; remote input waits.
  local,
}

/// A clock for the pointers and indications to measure time by, in place of the
/// wall clock (tests that step time by hand).
@visibleForTesting
Duration Function()? collabClockOverride;

enum CollabToastKind { joined, left, blocked, rejected, shared, inkCleared, followSwitched, failed }

/// A short note at the top of the picture. The words are made by the widget that
/// shows it, so that they follow the language.
@immutable
class CollabToast {
  const CollabToast({
    required this.id,
    required this.kind,
    this.people = const [],
    this.count = 0,
    this.action,
    this.locked = false,
  });

  final int id;
  final CollabToastKind kind;

  /// Who it is about; several for a merged arrival or departure.
  final List<CollaborationParticipant> people;

  /// How many arrived or left (a merged note names the first of them); for a switch of
  /// the picture, the number of the display it went to.
  final int count;
  final CollaborationSharedAction? action;

  /// For a blocked click: the operator locked control.
  final bool locked;

  CollaborationParticipant? get person => people.isEmpty ? null : people.first;
}

/// What a session knows about the other people on the computer it controls:
/// the roster, who is operating, pending requests, and the short notes that go
/// with them. It does nothing while the phone is the only controller, so that a
/// single connection looks exactly as it always did.
class SessionCollab extends ChangeNotifier {
  /// [grants] is the stream of what this phone may do in the session, where the session has
  /// one: without the right to view, the operator's cursor is not kept.
  SessionCollab(
    this.access, {
    Duration Function()? clock,
    Stream<Set<SessionPermission>>? grants,
    Set<SessionPermission>? granted,
    Stream<List<RemoteDisplay>>? displays,
    List<RemoteDisplay> currentDisplays = const [],
  }) : _clock = clock ?? collabClockOverride ?? _wallClock() {
    scene = CollabScene(_clock);
    _state = access.state;
    _mayView = granted?.contains(SessionPermission.view) ?? true;
    target.value = _mayView ? access.holderPosition : null;
    _matched = _hasMatch(currentDisplays);
    use = DesktopUseNotice(_clock)..update(_state, matched: _matched);
    _subs.addAll([
      access.changes.listen(_onState),
      access.holderPositions.listen(_onCursor),
      if (grants != null) grants.listen(_onGrants),
      if (displays != null) displays.listen(_onDisplays),
      access.pointers.listen(scene.movePointer),
      access.signals.listen(scene.addSignal),
      access.notices.listen(_onNotice),
    ]);
    _reconcile();
  }

  /// The collaboration of [session], or null when it has none.
  static SessionCollab? of(RemoteSession session, {Duration Function()? clock}) {
    final access = session.collaboration;
    if (access == null) return null;
    final assistance = session is SessionAssistance ? session as SessionAssistance : null;
    return SessionCollab(
      access,
      clock: clock,
      grants: assistance?.permissionChanges,
      granted: assistance?.grantedPermissions,
      displays: session.displays,
      currentDisplays: session.currentDisplays,
    );
  }

  static Duration Function() _wallClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final SessionCollaborationAccess access;
  final Duration Function() _clock;

  /// The clock the pointers and notes of this session keep time by, for what is drawn along
  /// with them.
  Duration Function() get clock => _clock;
  late final CollabScene scene;

  /// Where the real cursor of whoever operates is, as the computer last reported it; null when
  /// there is none. It changes with every sample the computer sends, which would be far too
  /// often for everything that listens to this object: the parts that follow the cursor listen
  /// here. Whether it is followed at all is for the follower to say.
  final ValueNotifier<CollaborationPoint?> target = ValueNotifier(null);
  final List<StreamSubscription<Object?>> _subs = [];
  late CollaborationState _state;
  bool _disposed = false;

  /// How long a note stays up.
  static const Duration noteLife = Duration(seconds: 3);
  static const Duration blockedLife = Duration(milliseconds: 3600);
  static const Duration lockedLife = Duration(seconds: 6);

  /// A request for control that is not answered goes away after this long.
  static const Duration requestLife = Duration(seconds: 30);

  /// Arrivals and departures that follow each other this closely become one note.
  static const Duration mergeWindow = Duration(milliseconds: 600);

  /// A second blocked-input note of the same kind is not shown within this long.
  static const Duration blockedQuiet = Duration(seconds: 4);

  /// Told when a click from this phone was held back, for a light buzz.
  VoidCallback? onBlocked;

  // The roster ---------------------------------------------------------------

  CollaborationState get state => _state;
  int? get selfId => _state.selfId;

  CollaborationParticipant? person(int? id) {
    if (id == null) return null;
    for (final p in _state.participants) {
      if (p.id == id) return p;
    }
    return null;
  }

  CollaborationParticipant? get self => person(selfId);

  /// Controllers (people and agents) on the computer, this phone included: the
  /// user at the computer is not counted.
  int get peerCount =>
      _state.participants.where((p) => p.kind != CollaborationParticipantKind.local).length;

  /// More than one controller: this is when the interface shows anything.
  bool get multi => _state.supported && selfId != null && peerCount >= 2;

  bool get canInput => self?.canInput ?? false;

  /// Who is shown, in order: this phone, then whoever operates, then the rest by
  /// when they came. The user at the computer is listed only while they operate.
  List<CollaborationParticipant> get roster {
    if (!multi) return const [];
    final out = <CollaborationParticipant>[];
    final me = self;
    if (me != null) out.add(me);
    final holder = this.holder;
    if (holder != null &&
        holder.id != selfId &&
        holder.kind != CollaborationParticipantKind.local) {
      out.add(holder);
    }
    for (final p in _state.participants) {
      if (p.kind == CollaborationParticipantKind.local || out.contains(p)) continue;
      out.add(p);
    }
    for (final p in _state.participants) {
      if (p.kind == CollaborationParticipantKind.local && localShown) out.add(p);
    }
    return out;
  }

  /// The user at the computer has a row only while they operate.
  bool get localShown => _state.mode == CollaborationMode.local || _state.holderId == 0;

  CollaborationParticipant? get holder => person(_state.holderId);

  // Others at the computer when this phone connected ---------------------------

  /// The card about others who were already using the computer.
  late final DesktopUseNotice use;
  bool _matched = false;

  /// This phone never matches its own window, so a matched display is somebody else's.
  static bool _hasMatch(List<RemoteDisplay> displays) =>
      displays.any((d) => d.kind == RemoteDisplayKind.windowMatch);

  void _onDisplays(List<RemoteDisplay> displays) {
    _matched = _hasMatch(displays);
    use.update(_state, matched: _matched);
    _changed();
  }

  /// Leaves the others alone.
  void dismissUse() {
    use.dismiss();
    _changed();
  }

  // Voice --------------------------------------------------------------------

  /// A call of several people is going on: the interface says so only while this phone is
  /// not the only controller.
  bool get voiceActive => multi && _state.voiceActive;

  /// Everybody in the call, this phone and the user at the computer included.
  int get voiceCount => voiceActive ? _state.participants.where((p) => p.inVoice).length : 0;

  /// Somebody besides this phone is in the call.
  bool get othersInVoice => multi && _state.participants.any((p) => p.inVoice && p.id != selfId);

  /// Somebody is talking right now.
  bool get anyoneTalking => multi && _state.participants.any((p) => p.talking);

  /// The call goes on and the user at the computer has not joined it.
  bool get localOutOfVoice {
    if (!voiceActive) return false;
    final local = person(0);
    return local != null && !local.inVoice;
  }

  // Control ------------------------------------------------------------------

  CollabControl get control {
    if (!multi) return CollabControl.idle;
    final holderId = _state.holderId;
    if (_state.mode == CollaborationMode.local || holderId == 0) return CollabControl.local;
    if (holderId == null || _state.mode == CollaborationMode.idle) return CollabControl.idle;
    if (holderId == selfId) return CollabControl.mine;
    return _state.mode == CollaborationMode.locked
        ? CollabControl.theirsLocked
        : CollabControl.theirs;
  }

  bool get iAmHolder => control == CollabControl.mine;
  bool get mineLocked => iAmHolder && _state.mode == CollaborationMode.locked;

  /// Clicks from this phone only point, and moves are pointer samples for the
  /// others: the phone's pointer is its own, not the computer's.
  bool get pointsOnly => multi && !iAmHolder;

  /// Features that change the computer for everybody are the operator's.
  bool get restrictsShared => multi && !iAmHolder;

  bool get iAmRequesting => selfId != null && _state.requestingIds.contains(selfId);

  /// Whoever asked for control, while this phone holds it and the ask is fresh.
  List<CollaborationParticipant> get requests => [
    for (final id in _state.requestingIds)
      if (iAmHolder && _pending.contains(id) && !_expired.contains(id)) ?person(id),
  ];

  final Set<int> _pending = {};
  final Set<int> _expired = {};
  final Map<int, Timer> _requestTimers = {};

  // Notes --------------------------------------------------------------------

  final List<CollabToast> _toasts = [];
  final Map<int, Timer> _toastTimers = {};
  int _nextToast = 1;
  final List<CollaborationParticipant> _arrived = [];
  final List<CollaborationParticipant> _departed = [];
  Timer? _mergeTimer;
  String? _lastBlockedKey;
  Duration _lastBlockedAt = Duration.zero;

  List<CollabToast> get toasts => List.unmodifiable(_toasts);

  /// Whether a command is on its way (its buttons wait).
  bool get busy => _busy;
  bool _busy = false;

  // Events -------------------------------------------------------------------

  bool _mayView = true;

  void _onCursor(CollaborationPoint? point) {
    if (_mayView) target.value = point;
  }

  /// This phone may no longer view the computer, or may again: with the right gone there is no
  /// cursor to keep, whatever the last sample said; with it back, it is where the computer last
  /// had it.
  void _onGrants(Set<SessionPermission> grants) {
    _mayView = grants.contains(SessionPermission.view);
    target.value = _mayView ? access.holderPosition : null;
  }

  void _onState(CollaborationState state) {
    final previous = _state;
    _state = state;
    // The cursor that was reported is the last operator's. With somebody else operating, or
    // nobody, it is no longer where anybody is; the next sample brings the new place.
    if (previous.holderId != state.holderId) target.value = null;
    // The cursor of the operator does not come with the snapshot: it has a stream of its own,
    // so that its motion rebuilds nothing. A snapshot that says nothing new leaves things alone.
    if (_sameState(previous, state)) return;
    use.update(state, matched: _matched);
    scene.retain({for (final p in state.participants) p.id});
    if (!multi) scene.clear();
    _reconcile();
    // Whoever operates now has no use for a note that says somebody else does.
    if (iAmHolder) _dropToasts((t) => t.kind == CollabToastKind.blocked);
    _changed();
  }

  static bool _sameState(CollaborationState a, CollaborationState b) {
    if (a.supported != b.supported ||
        a.selfId != b.selfId ||
        a.mode != b.mode ||
        a.holderId != b.holderId ||
        a.since != b.since ||
        a.followOperator != b.followOperator ||
        a.followTargetDisplayId != b.followTargetDisplayId ||
        a.voiceActive != b.voiceActive ||
        a.canDisconnectOthers != b.canDisconnectOthers ||
        a.disconnectSupported != b.disconnectSupported ||
        !listEquals(a.requestingIds, b.requestingIds) ||
        a.participants.length != b.participants.length) {
      return false;
    }
    for (var i = 0; i < a.participants.length; i++) {
      final x = a.participants[i];
      final y = b.participants[i];
      if (x.id != y.id ||
          x.displayName != y.displayName ||
          x.platform != y.platform ||
          x.colorIndex != y.colorIndex ||
          x.kind != y.kind ||
          x.canInput != y.canInput ||
          x.speaking != y.speaking ||
          x.inVoice != y.inVoice ||
          x.voiceMuted != y.voiceMuted ||
          x.voiceMutedByHost != y.voiceMutedByHost ||
          x.matchingWindow != y.matchingWindow ||
          !listEquals(x.remoteApps, y.remoteApps)) {
        return false;
      }
    }
    return true;
  }

  void _reconcile() {
    final wanted = iAmHolder ? _state.requestingIds.toSet() : <int>{};
    for (final id in wanted) {
      if (_pending.add(id)) {
        _requestTimers[id] = Timer(requestLife, () {
          _expired.add(id);
          _changed();
        });
      }
    }
    for (final id in _pending.difference(wanted)) {
      _requestTimers.remove(id)?.cancel();
      _expired.remove(id);
    }
    _pending.retainAll(wanted);
  }

  void _onNotice(CollaborationNotice notice) {
    final who = notice.participant;
    switch (notice.kind) {
      case CollaborationNoticeKind.joined:
        _arrive(who, _arrived);
      case CollaborationNoticeKind.left:
        _arrive(who, _departed);
      case CollaborationNoticeKind.blocked:
        _blocked(who);
      case CollaborationNoticeKind.requestRejected:
        if (who.id != selfId) _addToast(CollabToastKind.rejected, people: [who], life: noteLife);
      case CollaborationNoticeKind.sharedAction:
        if (who.id != selfId && multi) {
          _addToast(
            CollabToastKind.shared,
            people: [who],
            action: notice.action,
            life: const Duration(seconds: 4),
          );
        }
      case CollaborationNoticeKind.controlRequested:
        // The card follows the roster's list of requests, not this event.
        break;
    }
  }

  void _arrive(CollaborationParticipant who, List<CollaborationParticipant> into) {
    if (who.id == selfId || who.kind == CollaborationParticipantKind.local) return;
    into.add(who);
    _mergeTimer ??= Timer(mergeWindow, _flushMembership);
  }

  void _flushMembership() {
    _mergeTimer = null;
    if (_disposed) return;
    if (_arrived.isNotEmpty) {
      _addToast(
        CollabToastKind.joined,
        people: List.of(_arrived),
        count: _arrived.length,
        life: noteLife,
      );
    }
    if (_departed.isNotEmpty) {
      _addToast(
        CollabToastKind.left,
        people: List.of(_departed),
        count: _departed.length,
        life: noteLife,
      );
    }
    _arrived.clear();
    _departed.clear();
  }

  void _blocked(CollaborationParticipant operator) {
    if (iAmHolder) return;
    final locked = _state.mode == CollaborationMode.locked && _state.holderId == operator.id;
    final key = '${operator.id}/$locked';
    final now = _clock();
    if (key == _lastBlockedKey && now - _lastBlockedAt < blockedQuiet) return;
    _lastBlockedKey = key;
    _lastBlockedAt = now;
    _dropToasts((t) => t.kind == CollabToastKind.blocked);
    _addToast(
      CollabToastKind.blocked,
      people: [operator],
      locked: locked,
      life: locked ? lockedLife : blockedLife,
    );
    onBlocked?.call();
  }

  void _addToast(
    CollabToastKind kind, {
    List<CollaborationParticipant> people = const [],
    int count = 0,
    CollaborationSharedAction? action,
    bool locked = false,
    required Duration life,
  }) {
    final id = _nextToast++;
    _toasts.add(
      CollabToast(
        id: id,
        kind: kind,
        people: people,
        count: count,
        action: action,
        locked: locked,
      ),
    );
    while (_toasts.length > 3) {
      _removeToast(_toasts.first.id);
    }
    _toastTimers[id] = Timer(life, () => dismiss(id));
    _changed();
  }

  void _dropToasts(bool Function(CollabToast) test) {
    for (final t in _toasts.where(test).toList()) {
      _removeToast(t.id);
    }
  }

  void _removeToast(int id) {
    _toastTimers.remove(id)?.cancel();
    _toasts.removeWhere((t) => t.id == id);
  }

  /// Somebody else wiped all the ink this phone was showing.
  void noteInkCleared(CollaborationParticipant who) =>
      _addToast(CollabToastKind.inkCleared, people: [who], life: noteLife);

  /// The picture went to display [number] after the person who operates.
  void noteFollowSwitched(CollaborationParticipant who, int number) =>
      _addToast(CollabToastKind.followSwitched, people: [who], count: number, life: noteLife);

  /// Takes a note away.
  void dismiss(int id) {
    if (!_toasts.any((t) => t.id == id)) return;
    _removeToast(id);
    _changed();
  }

  // Commands -----------------------------------------------------------------

  /// Takes control when nobody holds it, or asks whoever does.
  Future<void> requestControl() => _run(access.requestControl);

  Future<void> giveBack() => _run(access.giveBackControl);

  /// Withdraws this phone's request for control. Whether it still waits is what the
  /// computer says ([iAmRequesting]); nothing is assumed here.
  Future<void> cancelRequest() => _run(access.cancelRequest);

  /// Turns following the operator on or off.
  Future<void> setFollowOperator(bool enabled) => _run(() => access.setFollowOperator(enabled));

  /// Whether the picture is meant to follow the operator at all.
  bool get followOperator => _state.followOperator;

  Future<void> setLocked(bool locked) => _run(() => access.setLocked(locked));

  Future<void> answer(int participantId, {required bool accept}) =>
      _run(() => access.answerRequest(participantId, accept: accept));

  /// Ends the sessions of [people]. The buttons wait until they are gone, which is when
  /// their windows and displays are back. Completes with what went wrong, if anything.
  Future<Object?> disconnect(List<CollaborationParticipant> people) => _run(() async {
    final ids = {for (final p in people) p.id};
    bool gone(CollaborationState state) => !state.participants.any((p) => ids.contains(p.id));
    for (final id in ids.where((id) => person(id) != null)) {
      await access.disconnectParticipant(id);
    }
    if (!gone(access.state)) {
      await access.changes.firstWhere(gone).timeout(const Duration(seconds: 10));
    }
  });

  Future<Object?> _run(Future<void> Function() command) async {
    if (_busy) return null;
    _busy = true;
    _changed();
    try {
      await command();
      return null;
    } on Object catch (e) {
      if (!_disposed) _addToast(CollabToastKind.failed, life: noteLife);
      return e;
    } finally {
      _busy = false;
      _changed();
    }
  }

  /// Asks the computer how many other people a power action would disconnect.
  Future<CollaborationPowerConfirmation> preparePower(RemotePowerAction action) =>
      access.preparePowerAction(action);

  /// Runs a power action the person confirmed, if the number they were told still holds. A
  /// restart can come back to the session ([reconnect]).
  Future<void> confirmPower(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) => access.confirmPowerAction(confirmation, reconnect: reconnect);

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _mergeTimer?.cancel();
    for (final timer in [..._toastTimers.values, ..._requestTimers.values]) {
      timer.cancel();
    }
    scene.dispose();
    target.dispose();
    super.dispose();
  }
}
