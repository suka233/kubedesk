import 'dart:async';
import 'dart:convert';

import '../api/assistance.dart';
import '../api/collaboration.dart';
import '../api/errors.dart';

typedef _Call = Future<String> Function(Map<String, Object?> request);

CollaborationPlatform collaborationPlatform(int value) =>
    value >= 0 && value < CollaborationPlatform.values.length
    ? CollaborationPlatform.values[value]
    : CollaborationPlatform.unknown;

/// Splits the text of a session end event into its reason and, when another controller
/// ended the session, that controller's name.
({String reason, String? by}) nativeEndReason(String text) {
  if (!text.startsWith('{')) return (reason: text, by: null);
  final value = jsonDecode(text) as Map<String, dynamic>;
  return (reason: value['reason'] as String, by: value['disconnected_by'] as String?);
}

CollaborationParticipant nativeCollaborationParticipant(Map<String, dynamic> value) =>
    CollaborationParticipant(
      id: value['id'] as int,
      displayName: value['display_name'] as String,
      platform: collaborationPlatform(value['platform'] as int),
      colorIndex: value['color'] as int,
      kind: CollaborationParticipantKind.values[value['kind'] as int],
      canInput: value['can_input'] as bool,
      speaking: value['speaking'] as bool,
      inVoice: value['in_voice'] as bool? ?? false,
      voiceMuted: value['voice_muted'] as bool? ?? false,
      voiceMutedByHost: value['voice_muted_by_host'] as bool? ?? false,
      remoteApps: List.unmodifiable(
        (value['app_views'] as List<dynamic>? ?? const []).cast<String>(),
      ),
      matchingWindow: value['window_match'] as bool? ?? false,
    );

CollaborationState _state(Map<String, dynamic> value) => CollaborationState(
  supported: true,
  participants: List.unmodifiable(
    (value['participants'] as List<dynamic>).map(
      (row) => nativeCollaborationParticipant(row as Map<String, dynamic>),
    ),
  ),
  selfId: value['self_id'] as int?,
  mode: CollaborationMode.values[value['mode'] as int],
  holderId: value['holder_id'] as int?,
  since: switch (value['since_ms']) {
    final int ms when ms > 0 => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    _ => null,
  },
  requestingIds: List.unmodifiable((value['requesting_ids'] as List<dynamic>).cast<int>()),
  holderPosition: _readPoint(value['holder_position'] as Map<String, dynamic>?),
  holderDisplayId: value['holder_display_id'] as int?,
  followOperator: value['follow_operator'] as bool? ?? true,
  voiceActive: value['voice_active'] as bool? ?? false,
  disconnectSupported: value['can_disconnect'] != null,
  canDisconnectOthers: value['can_disconnect'] as bool? ?? false,
);

CollaborationPoint? _readPoint(Map<String, dynamic>? point) => point == null
    ? null
    : CollaborationPoint(
        displayId: point['display_id'] as int,
        x: (point['x'] as num).toDouble(),
        y: (point['y'] as num).toDouble(),
      );

CollaborationPointer _pointer(Map<String, dynamic> value) => CollaborationPointer(
  value['participant_id'] as int,
  _readPoint(value['point'] as Map<String, dynamic>?),
);

CollaborationNotice? _notice(Map<String, dynamic> value) {
  final kind = (value['kind'] as int) - 1;
  if (kind < 0 || kind >= CollaborationNoticeKind.values.length) return null;
  final actor = value['participant'] as Map<String, dynamic>?;
  if (actor == null) return null;
  return CollaborationNotice(
    CollaborationNoticeKind.values[kind],
    nativeCollaborationParticipant(actor),
    action: switch (value['shared_action']) {
      1 => CollaborationSharedAction.matchWindow,
      2 => CollaborationSharedAction.virtualDisplay,
      4 => CollaborationSharedAction.switchDirection,
      5 => CollaborationSharedAction.lockScreen,
      6 => CollaborationSharedAction.logout,
      7 => CollaborationSharedAction.restart,
      _ => null,
    },
  );
}

class NativeSessionCollaboration implements SessionCollaborationAccess {
  NativeSessionCollaboration(this._call, this._assist);

  final _Call _call;
  final Future<void> Function(Map<String, Object?>) _assist;
  CollaborationState _value = const CollaborationState();
  CollaborationPoint? _holderPosition;
  final _changes = StreamController<CollaborationState>.broadcast();
  final _holderPositions = StreamController<CollaborationPoint?>.broadcast();
  final _pointers = StreamController<CollaborationPointer>.broadcast();
  final _signals = StreamController<CollaborationPointer>.broadcast();
  final _notices = StreamController<CollaborationNotice>.broadcast();

  @override
  CollaborationState get state => _value;
  @override
  Stream<CollaborationState> get changes => _changes.stream;
  @override
  CollaborationPoint? get holderPosition => _holderPosition;
  @override
  Stream<CollaborationPoint?> get holderPositions => _holderPositions.stream;
  @override
  Stream<CollaborationPointer> get pointers => _pointers.stream;
  @override
  Stream<CollaborationPointer> get signals => _signals.stream;
  @override
  Stream<CollaborationNotice> get notices => _notices.stream;

  void receive(String kind, String text) {
    final value = jsonDecode(text) as Map<String, dynamic>?;
    switch (kind) {
      case 'collaboration_state':
        final next = value == null ? const CollaborationState() : _state(value);
        final clear =
            _value.selfId != next.selfId ||
            _value.holderId != next.holderId ||
            _value.holderDisplayId != next.holderDisplayId;
        _value = next;
        _changes.add(_value);
        if (clear && _holderPosition != null) {
          _holderPosition = null;
          _holderPositions.add(null);
        }
      case 'collaboration_holder_position':
        final position = _pointer(value!);
        final point = position.point;
        if (point != null &&
            _value.selfId != null &&
            position.participantId == _value.holderId &&
            point.displayId == _value.holderDisplayId) {
          _holderPosition = point;
          _holderPositions.add(point);
        }
      case 'collaboration_pointer':
        _pointers.add(_pointer(value!));
      case 'collaboration_signal':
        _signals.add(_pointer(value!));
      case 'collaboration_notice':
        if (_notice(value!) case final notice?) _notices.add(notice);
    }
  }

  Future<void> _command(String kind, [Map<String, Object?> fields = const {}]) async {
    await _call({'kind': 'collaboration_$kind', ...fields});
  }

  @override
  Future<void> requestControl() => _command('request');
  @override
  Future<void> cancelRequest() => _command('cancel_request');
  @override
  Future<void> setFollowOperator(bool enabled) => _command('follow_operator', {'enabled': enabled});
  @override
  Future<void> giveBackControl() => _command('give_back');
  @override
  Future<void> setLocked(bool locked) => _command('lock', {'locked': locked});
  @override
  Future<void> answerRequest(int participantId, {required bool accept}) =>
      _command('answer', {'participant_id': participantId, 'allow': accept});
  @override
  Future<void> disconnectParticipant(int participantId) =>
      _command('disconnect', {'participant_id': participantId});

  Map<String, Object?> _point(CollaborationPoint point) => {
    'display_id': point.displayId,
    'x': point.x,
    'y': point.y,
  };

  @override
  Future<void> movePointer(CollaborationPoint point) => _command('pointer', _point(point));
  @override
  Future<void> hidePointer() => _command('hide');
  @override
  Future<void> signal(CollaborationPoint point) => _command('signal', _point(point));

  @override
  Future<CollaborationPowerConfirmation> preparePowerAction(RemotePowerAction action) async {
    final result = await _call({'kind': 'collaboration_power_preview', 'action': action.name});
    return CollaborationPowerConfirmation(action, int.parse(result));
  }

  @override
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) async {
    if (reconnect) {
      if (confirmation.action != RemotePowerAction.restart) {
        throw const KdError('invalid_argument', 'Reconnect requires restart');
      }
      await _assist({
        'kind': 'restart',
        'reconnect': true,
        'expected_other_participants': confirmation.otherParticipants,
      });
    } else {
      await _command('power_confirm', {
        'action': confirmation.action.name,
        'other_participants': confirmation.otherParticipants,
      });
    }
  }

  Future<void> dispose() async {
    await Future.wait([
      _changes.close(),
      _holderPositions.close(),
      _pointers.close(),
      _signals.close(),
      _notices.close(),
    ]);
  }
}

class NativeHostCollaboration implements HostCollaborationAccess {
  NativeHostCollaboration(this._call);

  final _Call _call;
  List<HostCollaborationDesktop> _desktops = const [];
  final _changes = StreamController<List<HostCollaborationDesktop>>.broadcast();
  final _notices = StreamController<HostCollaborationNotice>.broadcast();

  @override
  List<HostCollaborationDesktop> get desktops => _desktops;
  @override
  Stream<List<HostCollaborationDesktop>> get changes => _changes.stream;
  @override
  Stream<HostCollaborationNotice> get notices => _notices.stream;

  void receive(String kind, String text) {
    final value = jsonDecode(text);
    if (kind == 'host_collaboration') {
      _desktops = List.unmodifiable(
        (value as List<dynamic>? ?? []).map((entry) {
          final desktop = entry as Map<String, dynamic>;
          return HostCollaborationDesktop(
            desktop['desktop_id'] as String,
            _state(desktop['state'] as Map<String, dynamic>),
            Map.unmodifiable(
              (desktop['sessions'] as Map<String, dynamic>).map(
                (key, session) => MapEntry(int.parse(key), session as String),
              ),
            ),
          );
        }),
      );
      _changes.add(_desktops);
    } else {
      final event = value as Map<String, dynamic>;
      if (_notice(event['event'] as Map<String, dynamic>) case final notice?) {
        _notices.add(HostCollaborationNotice(event['desktop_id'] as String, notice));
      }
    }
  }

  Future<void> _command(String kind, String desktop, [int? participant]) async {
    await _call({
      'kind': 'host_collaboration_$kind',
      'id': desktop,
      if (participant != null) 'text': participant.toString(),
    });
  }

  @override
  Future<void> reclaim(String desktopId) => _command('reclaim', desktopId);
  @override
  Future<void> unlock(String desktopId) => _command('unlock', desktopId);
  @override
  Future<void> transfer(String desktopId, int participantId) =>
      _command('transfer', desktopId, participantId);

  @override
  Future<void> muteVoiceParticipant(String desktopId, int participantId) =>
      _command('mute_voice', desktopId, participantId);

  @override
  Future<void> joinLocalVoice(String desktopId) => _command('join_local_voice', desktopId);

  @override
  Future<void> setLocalVoiceMuted(String desktopId, bool muted) async {
    await _call({'kind': 'host_collaboration_mute_local_voice', 'id': desktopId, 'enabled': muted});
  }

  @override
  Future<void> leaveLocalVoice(String desktopId) => _command('leave_local_voice', desktopId);

  Future<void> dispose() async {
    await Future.wait([_changes.close(), _notices.close()]);
  }
}
