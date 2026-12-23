import 'dart:async';
import 'dart:math' as math;

import '../api/assistance.dart';
import '../api/collaboration.dart';
import '../api/errors.dart';
import '../api/voice.dart';

/// Scriptable collaboration room with an optional mock viewer.
class MockSessionCollaboration implements SessionCollaborationAccess {
  MockSessionCollaboration({
    String? viewerName,
    CollaborationPlatform platform = CollaborationPlatform.linux,
    bool canInput = true,
    this._onPower,
  }) {
    _people[0] = CollaborationParticipant(
      id: 0,
      displayName: 'Local',
      platform: platform,
      colorIndex: 0,
      kind: CollaborationParticipantKind.local,
      canInput: true,
    );
    if (viewerName != null) {
      _selfId = simulateJoin(viewerName, platform: platform, canInput: canInput);
      _publish();
    }
  }

  final _people = <int, CollaborationParticipant>{};
  final _voice = <int, ({bool muted, bool byHost, bool speaking})>{};
  final Future<void> Function(RemotePowerAction, bool)? _onPower;

  /// Told when the viewer disconnects a participant, before that one leaves.
  void Function(int participantId)? onDisconnect;
  bool? _canDisconnectOthers;
  final _pending = <int>{};
  final _animations = <int, Timer>{};
  final _changes = StreamController<CollaborationState>.broadcast();
  final _holderPositions = StreamController<CollaborationPoint?>.broadcast();
  final _pointers = StreamController<CollaborationPointer>.broadcast();
  final _signals = StreamController<CollaborationPointer>.broadcast();
  final _notices = StreamController<CollaborationNotice>.broadcast();
  int _next = 1;
  int? _selfId;
  int? _holder;
  bool _locked = false;
  Timer? _local;
  DateTime _since = DateTime.now().toUtc();
  bool _supported = true;
  bool _followOperator = true;
  CollaborationPoint? _realCursor;
  CollaborationPoint? _publishedCursor;
  int? _publishedHolder;

  /// Most recent spectator point sent by the mock viewer.
  CollaborationPoint? outgoingPointer;

  @override
  CollaborationState get state => CollaborationState(
    supported: _supported,
    participants: _supported ? List.unmodifiable(_people.values.map(_withVoice)) : const [],
    selfId: _supported ? _selfId : null,
    mode: !_supported
        ? CollaborationMode.idle
        : _local != null
        ? CollaborationMode.local
        : _holder == null
        ? CollaborationMode.idle
        : _locked
        ? CollaborationMode.locked
        : CollaborationMode.automatic,
    holderId: _holderId,
    since: _supported ? _since : null,
    requestingIds: _supported ? List.unmodifiable(_pending) : const [],
    holderDisplayId: holderPosition?.displayId,
    followOperator: _followOperator,
    voiceActive: _supported && _voice.isNotEmpty,
    disconnectSupported: _supported && _canDisconnectOthers != null,
    canDisconnectOthers:
        _supported && (_canDisconnectOthers ?? false) && (_people[_selfId]?.canInput ?? false),
  );

  CollaborationParticipant _withVoice(CollaborationParticipant participant) {
    final state = _voice[participant.id];
    if (state == null) return participant;
    return CollaborationParticipant(
      id: participant.id,
      displayName: participant.displayName,
      platform: participant.platform,
      colorIndex: participant.colorIndex,
      kind: participant.kind,
      canInput: participant.canInput,
      inVoice: true,
      voiceMuted: state.muted,
      voiceMutedByHost: state.byHost,
      speaking: state.speaking,
      remoteApps: participant.remoteApps,
      matchingWindow: participant.matchingWindow,
    );
  }

  @override
  Stream<CollaborationState> get changes => _changes.stream;
  @override
  CollaborationPoint? get holderPosition => _holderId == null ? null : _realCursor;
  @override
  Stream<CollaborationPoint?> get holderPositions => _holderPositions.stream;
  @override
  Stream<CollaborationPointer> get pointers => _pointers.stream;
  @override
  Stream<CollaborationPointer> get signals => _signals.stream;
  @override
  Stream<CollaborationNotice> get notices => _notices.stream;

  int? get _holderId => !_supported ? null : (_local != null ? 0 : _holder);

  void _publish() {
    _changes.add(state);
    _publishHolderPosition();
  }

  void _publishHolderPosition() {
    final point = holderPosition;
    if (_publishedCursor == null && point == null) return;
    if (_publishedHolder == _holderId &&
        _publishedCursor?.displayId == point?.displayId &&
        _publishedCursor?.x == point?.x &&
        _publishedCursor?.y == point?.y) {
      return;
    }
    _publishedCursor = point;
    _publishedHolder = _holderId;
    _holderPositions.add(point);
  }

  /// Updates the operator's display and real cursor position.
  void simulateHolderPosition(CollaborationPoint? point) {
    final previousDisplay = holderPosition?.displayId;
    _realCursor = point;
    if (holderPosition?.displayId != previousDisplay) {
      _publish();
    } else {
      _publishHolderPosition();
    }
  }

  /// Adds a participant to the ongoing voice call, starting it if needed.
  void simulateVoiceJoin(int participantId) {
    if (_people.containsKey(participantId) && !_voice.containsKey(participantId)) {
      _voice[participantId] = (muted: false, byHost: false, speaking: false);
      _publish();
    }
  }

  /// Removes a participant from the call.
  void simulateVoiceLeave(int participantId) {
    if (_voice.remove(participantId) == null) return;
    _endLocalVoiceIfAlone();
    _publish();
  }

  void _endLocalVoiceIfAlone() {
    if (_voice.length == 1) _voice.remove(0);
  }

  /// Changes a participant's microphone state. Set [byHost] for a host mute.
  void simulateVoiceMute(int participantId, bool muted, {bool byHost = false}) {
    final participant = _voice[participantId];
    if (participant == null) return;
    final forced = muted && byHost && participantId != 0;
    if (forced && participant.muted || participant.muted == muted && participant.byHost == forced) {
      return;
    }
    _voice[participantId] = (muted: muted, byHost: forced, speaking: false);
    _publish();
  }

  /// Provides a microphone RMS sample for a participant.
  void simulateVoiceLevel(int participantId, double rms) {
    final participant = _voice[participantId];
    if (participant == null || participant.muted) return;
    final speaking = participant.speaking ? rms >= 0.008 : rms > 0.015;
    if (speaking == participant.speaking) return;
    _voice[participantId] = (muted: false, byHost: false, speaking: speaking);
    _publish();
  }

  /// Toggles the negotiated capability for a mock viewer.
  void simulateSupport(bool supported) {
    _supported = supported;
    _publish();
  }

  /// Adds a remote or agent participant and returns its ID.
  int simulateJoin(
    String name, {
    CollaborationPlatform platform = CollaborationPlatform.linux,
    CollaborationParticipantKind kind = CollaborationParticipantKind.remote,
    bool canInput = true,
  }) {
    final id = _next++;
    final participant = CollaborationParticipant(
      id: id,
      displayName: name,
      platform: platform,
      colorIndex: (id - 1) % 8,
      kind: kind,
      canInput: canInput,
    );
    _people[id] = participant;
    _publish();
    _notices.add(CollaborationNotice(CollaborationNoticeKind.joined, participant));
    return id;
  }

  /// Changes whether the host lets the mock viewer disconnect other controllers. Null
  /// stands for a host without this ability.
  void simulateDisconnectPermission(bool? allowed) {
    _canDisconnectOthers = allowed;
    _publish();
  }

  /// Changes what a participant keeps open on the desktop.
  void simulateUse(int id, {List<String> remoteApps = const [], bool matchingWindow = false}) {
    final participant = _people[id];
    if (participant == null) return;
    _people[id] = CollaborationParticipant(
      id: id,
      displayName: participant.displayName,
      platform: participant.platform,
      colorIndex: participant.colorIndex,
      kind: participant.kind,
      canInput: participant.canInput,
      remoteApps: remoteApps,
      matchingWindow: matchingWindow,
    );
    _publish();
  }

  /// Removes a participant, ending its pointer animation and any lock it held.
  void simulateLeave(int id) {
    if (id == 0) return;
    final participant = _people.remove(id);
    if (participant == null) return;
    if (_voice.remove(id) != null) _endLocalVoiceIfAlone();
    stopPointerAnimation(id);
    _pointers.add(CollaborationPointer(id, null));
    _pending.remove(id);
    if (_holder == id) {
      _setHolder(null);
    } else {
      _publish();
    }
    _notices.add(CollaborationNotice(CollaborationNoticeKind.left, participant));
  }

  /// Sets the viewer's Input permission independently of the current holder.
  void simulateInputPermission(bool allowed) {
    final self = _people[_selfId];
    if (self == null || self.canInput == allowed) return;
    _people[self.id] = CollaborationParticipant(
      id: self.id,
      displayName: self.displayName,
      platform: self.platform,
      colorIndex: self.colorIndex,
      kind: self.kind,
      canInput: allowed,
    );
    if (!allowed) _pending.remove(self.id);
    if (!allowed && _holder == self.id) {
      _setHolder(null);
    } else {
      _publish();
    }
  }

  /// Changes the holder and optionally locks the grant for that participant.
  void simulateHolder(int? id, {bool locked = false}) => _setHolder(id, locked: locked);

  void _setHolder(int? id, {bool locked = false}) {
    if (id != null && _people[id]?.canInput != true) throw const KdError('permission_denied');
    if (_holder != id) _pending.clear();
    _holder = id;
    _locked = locked && id != null;
    _since = DateTime.now().toUtc();
    if (id != null) _pointers.add(CollaborationPointer(id, null));
    _publish();
  }

  /// Makes a participant ask whoever currently holds control.
  void simulateControlRequest(int id) {
    if (_people[id]?.canInput != true || id == _holder) return;
    if (_holder == null && _local == null) {
      _setHolder(id);
    } else if (_pending.add(id)) {
      _publish();
      _notices.add(CollaborationNotice(CollaborationNoticeKind.controlRequested, _people[id]!));
    }
  }

  /// Withdraws the named participant's pending request for control.
  void simulateCancelControlRequest(int participantId) {
    if (_pending.remove(participantId)) _publish();
  }

  /// Simulates somebody refusing a pending request from this viewer.
  void simulateRejection(int by) {
    _pending.remove(_selfId);
    _publish();
    _notice(CollaborationNoticeKind.requestRejected, by);
  }

  /// Emits the operation-blocked notice with the local user or named operator.
  void simulateBlocked({int? by}) {
    final id = by ?? state.holderId;
    if (id != null) _notice(CollaborationNoticeKind.blocked, id);
  }

  /// Pauses the remote holder and resumes its grant when the local user is idle.
  void simulateLocalActivity({Duration duration = const Duration(milliseconds: 1500)}) {
    final wasActive = _local != null;
    _local?.cancel();
    _local = Timer(duration, () {
      _local = null;
      _since = DateTime.now().toUtc();
      _publish();
    });
    if (!wasActive) {
      _since = DateTime.now().toUtc();
      _publish();
    }
  }

  /// Emits pointer motion for a specified participant. Null hides it.
  void simulatePointer(int id, CollaborationPoint? point) {
    if (_supported && _people.containsKey(id) && id != _selfId) {
      _pointers.add(CollaborationPointer(id, point));
    }
  }

  /// Emits a signal from a specified participant.
  void simulateSignal(int id, CollaborationPoint point) {
    if (_supported && _people.containsKey(id)) _signals.add(CollaborationPointer(id, point));
  }

  /// Publishes a completed host-wide action from a specified participant.
  void simulateSharedAction(int id, CollaborationSharedAction action) =>
      _notice(CollaborationNoticeKind.sharedAction, id, action: action);

  void _notice(CollaborationNoticeKind kind, int id, {CollaborationSharedAction? action}) {
    if (_people[id] case final person?) {
      _notices.add(CollaborationNotice(kind, person, action: action));
    }
  }

  /// Continuously moves a viewer's pointer around a circle on the given display.
  void startPointerAnimation(int id, {required int displayId}) {
    stopPointerAnimation(id);
    _animations[id] = Timer.periodic(const Duration(milliseconds: 34), (timer) {
      final angle = timer.tick / 15.0 + id;
      simulatePointer(
        id,
        CollaborationPoint(
          displayId: displayId,
          x: 0.5 + 0.27 * math.cos(angle),
          y: 0.5 + 0.27 * math.sin(angle),
        ),
      );
    });
  }

  /// Stops motion, leaving room for the view's own fade animation.
  void stopPointerAnimation(int id) => _animations.remove(id)?.cancel();

  bool get _owns => _supported && _selfId != null && _selfId == _holder && _local == null;

  void _requireControl() {
    if (!_owns) throw const KdError('permission_denied', 'Control is held by another participant');
  }

  /// Checks whether the viewer can perform a host-wide action.
  void requireSharedAction() {
    if (!_supported) throw const KdError('unsupported');
    if (_people.length > 2 && !_owns) {
      throw const KdError(
        KdErrorCode.controlRequired,
        'Only the current operator can use this action',
      );
    }
  }

  int get _otherCount => math.max(0, _people.length - 2);

  @override
  Future<void> requestControl() async {
    final me = _selfId;
    if (!_supported || me == null || _people[me]?.canInput != true) {
      throw const KdError('permission_denied');
    }
    simulateControlRequest(me);
  }

  @override
  Future<void> cancelRequest() async {
    if (!_supported || _selfId == null) throw const KdError('permission_denied');
    simulateCancelControlRequest(_selfId!);
  }

  @override
  Future<void> setFollowOperator(bool enabled) async {
    if (_followOperator == enabled) return;
    _followOperator = enabled;
    _publish();
  }

  @override
  Future<void> giveBackControl() async {
    _requireControl();
    _setHolder(null);
  }

  @override
  Future<void> setLocked(bool locked) async {
    _requireControl();
    _setHolder(_selfId, locked: locked);
  }

  @override
  Future<void> answerRequest(int participantId, {required bool accept}) async {
    _requireControl();
    if (!_pending.remove(participantId)) throw const KdError('unavailable', 'No pending request');
    if (accept) {
      _setHolder(participantId);
    } else {
      _publish();
    }
  }

  @override
  Future<void> disconnectParticipant(int participantId) async {
    if (!state.canDisconnectOthers || participantId == 0 || participantId == _selfId) {
      throw const KdError(KdErrorCode.permissionDenied);
    }
    if (!_people.containsKey(participantId)) throw const KdError('unavailable');
    onDisconnect?.call(participantId);
    simulateLeave(participantId);
  }

  @override
  Future<void> movePointer(CollaborationPoint point) async {
    if (!_supported) throw const KdError('unsupported');
    outgoingPointer = point;
  }

  @override
  Future<void> hidePointer() async {
    if (!_supported) throw const KdError('unsupported');
    outgoingPointer = null;
  }

  @override
  Future<void> signal(CollaborationPoint point) async {
    if (_selfId case final id?) simulateSignal(id, point);
  }

  @override
  Future<CollaborationPowerConfirmation> preparePowerAction(RemotePowerAction action) async {
    requireSharedAction();
    return CollaborationPowerConfirmation(
      action,
      action == RemotePowerAction.lock ? 0 : _otherCount,
    );
  }

  @override
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) async {
    if (reconnect && confirmation.action != RemotePowerAction.restart) {
      throw const KdError('invalid_argument', 'Reconnect requires restart');
    }
    final current = await preparePowerAction(confirmation.action);
    if (current.otherParticipants != confirmation.otherParticipants) {
      throw const KdError(
        KdErrorCode.confirmationChanged,
        'The number of affected controllers changed',
      );
    }
    await _onPower?.call(confirmation.action, reconnect);
  }

  void dispose() {
    _voice.clear();
    _local?.cancel();
    for (final timer in _animations.values) {
      timer.cancel();
    }
    for (final stream in [_changes, _holderPositions, _pointers, _signals, _notices]) {
      unawaited(stream.close());
    }
  }
}

/// Mock host panel controls for a standalone desktop.
class MockHostCollaboration implements HostCollaborationAccess {
  MockHostCollaboration({required CollaborationPlatform platform, this.microphonePermission})
    : room = MockSessionCollaboration(platform: platform);

  final MockSessionCollaboration room;
  final MicrophonePermission Function()? microphonePermission;
  final _sessions = <int, String>{};

  @override
  List<HostCollaborationDesktop> get desktops => room.state.participants.length <= 1
      ? const []
      : [HostCollaborationDesktop('0', room.state, Map.unmodifiable(_sessions))];
  @override
  Stream<List<HostCollaborationDesktop>> get changes => room.changes.map((_) => desktops);
  @override
  Stream<HostCollaborationNotice> get notices =>
      room.notices.map((notice) => HostCollaborationNotice('0', notice));

  void attach(String sessionId, String name, CollaborationPlatform platform, bool canInput) {
    final id = room.simulateJoin(name, platform: platform, canInput: canInput);
    _sessions[id] = sessionId;
  }

  void detach(String sessionId) {
    final id = _sessions.entries.where((entry) => entry.value == sessionId).firstOrNull?.key;
    if (id == null) return;
    _sessions.remove(id);
    room.simulateLeave(id);
  }

  void _requireDesktop(String id) {
    if (id != '0' || desktops.isEmpty) throw const KdError('unavailable', 'No such desktop');
  }

  @override
  Future<void> reclaim(String desktopId) async {
    _requireDesktop(desktopId);
    room.simulateHolder(null);
    room.simulateLocalActivity();
  }

  @override
  Future<void> unlock(String desktopId) async {
    _requireDesktop(desktopId);
    room.simulateHolder(room._holder);
  }

  @override
  Future<void> transfer(String desktopId, int participantId) async {
    _requireDesktop(desktopId);
    room.simulateHolder(participantId);
  }

  @override
  Future<void> muteVoiceParticipant(String desktopId, int participantId) async {
    _requireDesktop(desktopId);
    if (participantId == 0 || !room._voice.containsKey(participantId)) {
      throw const KdError('unavailable', 'Participant is outside the call');
    }
    room.simulateVoiceMute(participantId, true, byHost: true);
  }

  @override
  Future<void> joinLocalVoice(String desktopId) async {
    if (desktopId != '0' || !room._voice.keys.any((id) => id != 0)) {
      throw const KdError(
        KdErrorCode.noActiveGroupVoice,
        'No active group voice call on this desktop',
      );
    }
    if (room._voice.containsKey(0)) return;
    if (microphonePermission?.call()
        case MicrophonePermission.denied || MicrophonePermission.notDetermined) {
      throw const KdError('microphone_permission_denied', 'Microphone access is required');
    }
    room.simulateVoiceJoin(0);
  }

  @override
  Future<void> setLocalVoiceMuted(String desktopId, bool muted) async {
    _requireDesktop(desktopId);
    if (!room._voice.containsKey(0)) throw const KdError('unavailable');
    room.simulateVoiceMute(0, muted);
  }

  @override
  Future<void> leaveLocalVoice(String desktopId) async {
    _requireDesktop(desktopId);
    if (!room._voice.containsKey(0)) throw const KdError('unavailable');
    room.simulateVoiceLeave(0);
  }
}
