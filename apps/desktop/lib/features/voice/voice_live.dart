import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../util/second_clock.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/participant_style.dart';

/// How a call ended, for the line that tells it.
@immutable
class VoiceEnd {
  const VoiceEnd(this.reason, {this.wasIncoming = false});

  final VoiceEndReason reason;

  /// The call was still ringing on this side when it ended: a missed call
  /// rather than one nobody answered.
  final bool wasIncoming;
}

/// What the person has to do about the microphone before a call can go on.
enum VoiceMicGuide {
  /// The system has not been asked yet: say why the microphone is needed first.
  explain,

  /// The system refuses the microphone: it has to be allowed in the settings.
  denied,
}

/// The voice call of one session as the interface sees it: the state of the
/// call, how long it has lasted, and how it ended, for a short while.
///
/// It also holds the microphone question that comes before a call is placed or
/// answered, so that every place that shows the call shows it the same way: the
/// first time the system has not been asked, so the reason is told before the
/// system asks; a refused microphone points to the settings.
///
/// One of these exists per controller session and per hosted session; the
/// pieces that show a call (toolbar, badge, notice, control panel, call window)
/// all read the same object, so they never disagree.
///
/// Whether the controlled computer muted this side's microphone is not read from
/// the call: the roster ([collab]) says so with a flag of its own on this side's
/// entry, which stays until this side unmutes or mutes itself.
class VoiceLive extends ChangeNotifier {
  VoiceLive(
    this.session, {
    this.endNoticeFor = const Duration(seconds: 8),
    this.mutedNoticeFor = const Duration(seconds: 8),
    this.collab,
  }) : _state = session.state {
    final now = SecondClock.currentTime();
    if (_state?.phase == VoicePhase.active) _activeSince = now;
    if (_state?.phase == VoicePhase.incoming) _ringingSince = now;
    _sub = session.changes.listen(_apply);
    _hostMuted = _flagged;
    collab?.addListener(_onRoom);
    unawaited(refresh());
  }

  /// How long an incoming call rings before the core gives up on it.
  static const Duration ringDuration = Duration(seconds: 30);

  final VoiceSession session;

  /// The people of the session; null where there is no collaboration, as on the
  /// controlled computer's own side.
  final CollaborationLive? collab;

  /// How long the line about a finished call stays.
  final Duration endNoticeFor;

  /// How long the line that the computer muted this side stays.
  final Duration mutedNoticeFor;

  late final StreamSubscription<VoiceCallState?> _sub;
  VoiceCallState? _state;
  DateTime? _activeSince;
  DateTime? _ringingSince;
  VoiceEnd? _end;
  Timer? _endTimer;
  bool _hostMuted = false;
  bool _mutedByHost = false;
  Timer? _mutedTimer;
  VoiceMicGuide? _guide;
  Future<void> Function()? _afterGuide;
  bool _working = false;
  bool _disposed = false;

  /// Null while voice is not known to work on this session.
  VoiceCallState? get state => _state;

  /// The other side and this session can make voice calls at all.
  bool get available => _state != null;

  VoicePhase get phase => _state?.phase ?? VoicePhase.idle;
  bool get idle => phase == VoicePhase.idle;
  bool get ringingOut => phase == VoicePhase.outgoing;
  bool get ringingIn => phase == VoicePhase.incoming;
  bool get connecting => phase == VoicePhase.connecting;
  bool get active => phase == VoicePhase.active;

  /// Both sides are on the line, or about to be.
  bool get talking => connecting || active;

  bool get localMuted => _state?.localMuted ?? false;
  bool get peerMuted => _state?.peerMuted ?? false;

  /// An action of this side (placing, answering) is on its way.
  bool get working => _working;

  /// How the latest call ended, while it is worth telling; null otherwise.
  VoiceEnd? get end => _end;

  /// What to do about the microphone first; null while nothing is in the way.
  VoiceMicGuide? get guide => _guide;

  /// The call, or what became of it, or the microphone question, has a notice
  /// to show.
  bool get noticeShown => ringingOut || ringingIn || connecting || _end != null || _guide != null;

  /// [noticeShown], or the line that the computer muted this side, which only a
  /// session of several people [group] has.
  bool noticeShownIn({required bool group}) => noticeShown || (group && _mutedByHost);

  /// The computer that is controlled muted this side's microphone, which this
  /// side did not ask for, and it is still worth telling. It goes after
  /// [mutedNoticeFor] or when the person hides it, when the computer's mute no
  /// longer holds (this side unmuted or muted itself) and when the call ends; it
  /// comes once for each time the computer mutes.
  bool get mutedByHost => _mutedByHost;

  /// When the call went active; null otherwise.
  DateTime? get activeSince => _activeSince;

  /// How long the call has lasted at [now].
  Duration elapsed(DateTime now) {
    final since = _activeSince;
    return since == null ? Duration.zero : now.difference(since);
  }

  /// When the incoming call began to ring; null while it does not.
  DateTime? get ringingSince => _ringingSince;

  /// Seconds an incoming call keeps ringing at [now], counted down from
  /// [ringDuration]; never below zero.
  int ringSecondsLeft(DateTime now) {
    final since = _ringingSince;
    if (since == null) return 0;
    final left = ringDuration - now.difference(since);
    return left.isNegative ? 0 : (left.inMilliseconds / 1000).ceil();
  }

  /// Asks the core for the current state; the capability may have appeared.
  Future<void> refresh() async {
    try {
      _apply(await session.refresh());
    } on Object {
      // Nothing to show if the core cannot say; the call stays as it was.
    }
  }

  /// Hides the line that the computer muted this side.
  void dismissMutedByHost() {
    _mutedTimer?.cancel();
    if (!_mutedByHost) return;
    _mutedByHost = false;
    _notify();
  }

  /// Hides the line about the finished call.
  void dismissEnd() {
    _endTimer?.cancel();
    if (_end == null) return;
    _end = null;
    _notify();
  }

  /// Places a call, after the microphone is sorted out. Throws the bridge's
  /// error when it cannot be placed. Returns whether the call went out; false
  /// means the microphone has to be dealt with first (see [guide]).
  Future<bool> start() => _gated(session.call);

  /// Answers the call that rings, after the microphone is sorted out. Returns
  /// whether it was answered; false means the microphone has to be dealt with
  /// first (see [guide]) and the call keeps ringing.
  Future<bool> pickUp() => _gated(() => session.answer(_callId));

  /// The person understood why the microphone is needed: ask the system, and go
  /// on with what was begun when it is allowed.
  Future<bool> continueGuide() async {
    final next = _afterGuide;
    if (_guide != VoiceMicGuide.explain || next == null) return false;
    _setGuide(null);
    MicrophonePermission after;
    try {
      after = await session.requestMicrophonePermission();
    } on Object {
      after = MicrophonePermission.denied;
    }
    if (after == MicrophonePermission.denied || after == MicrophonePermission.notDetermined) {
      _setGuide(VoiceMicGuide.denied);
      return false;
    }
    return _attempt(next);
  }

  /// Puts the microphone question away; nothing was begun.
  void dismissGuide() => _setGuide(null);

  Future<bool> _gated(Future<Object?> Function() action) async {
    if (_working || _guide != null) return false;
    MicrophonePermission status;
    try {
      status = await session.microphonePermission();
    } on Object {
      // Not told: the core reports a missing permission itself.
      status = MicrophonePermission.unknown;
    }
    switch (status) {
      case MicrophonePermission.denied:
        _setGuide(VoiceMicGuide.denied);
        return false;
      case MicrophonePermission.notDetermined:
        _setGuide(VoiceMicGuide.explain, then: () async => action());
        return false;
      case MicrophonePermission.granted ||
          MicrophonePermission.unknown ||
          MicrophonePermission.unsupported:
        return _attempt(() async => action());
    }
  }

  /// Runs [action]; a microphone the core refuses leads to the guide instead of
  /// an error.
  Future<bool> _attempt(Future<void> Function() action) async {
    try {
      await _run(action);
      return true;
    } on Object catch (error) {
      if (!isMicrophoneDenied(error)) rethrow;
      dismissEnd();
      _setGuide(VoiceMicGuide.denied);
      return false;
    }
  }

  void _setGuide(VoiceMicGuide? guide, {Future<void> Function()? then}) {
    _guide = guide;
    _afterGuide = then;
    _notify();
  }

  /// [error] says the system refuses the microphone.
  static bool isMicrophoneDenied(Object error) =>
      error is KdError && error.code == 'microphone_permission_denied';

  Future<void> reject() => _run(() => session.reject(_callId));

  Future<void> hangUp() => _run(() => session.hangUp(_callId));

  Future<void> toggleMute() async {
    // Acting on the line about being muted is an answer to it.
    dismissMutedByHost();
    await _run(() => session.setMuted(_callId, !localMuted));
  }

  /// The roster says the computer's mute is in effect on this side.
  bool get _flagged => collab?.state.self?.voiceMutedByHost ?? false;

  void _onRoom() {
    final flagged = _flagged;
    if (flagged == _hostMuted) return;
    _hostMuted = flagged;
    _mutedTimer?.cancel();
    _mutedByHost = flagged;
    if (flagged) _mutedTimer = Timer(mutedNoticeFor, dismissMutedByHost);
    _notify();
  }

  int get _callId => _state?.id ?? (throw const KdError('closed', 'Voice call ended'));

  Future<void> _run(Future<Object?> Function() action) async {
    if (_working) return;
    _working = true;
    _notify();
    try {
      await action();
      // The core reports the new state itself; asking costs little and covers
      // an answer that arrives before the state does.
      await refresh();
    } finally {
      _working = false;
      _notify();
    }
  }

  void _apply(VoiceCallState? next) {
    final previous = _state;
    if (previous?.id == next?.id &&
        previous?.phase == next?.phase &&
        previous?.localMuted == next?.localMuted &&
        previous?.peerMuted == next?.peerMuted &&
        previous?.endReason == next?.endReason) {
      return;
    }
    _state = next;
    final before = previous?.phase ?? VoicePhase.idle;
    final now = next?.phase ?? VoicePhase.idle;
    final at = SecondClock.currentTime();
    if (now != VoicePhase.active) {
      _mutedTimer?.cancel();
      _mutedByHost = false;
    }
    if (now == VoicePhase.active) {
      if (before != VoicePhase.active) _activeSince = at;
    } else {
      _activeSince = null;
    }
    if (now == VoicePhase.incoming) {
      if (before != VoicePhase.incoming) _ringingSince = at;
    } else {
      _ringingSince = null;
    }
    if (now == VoicePhase.idle && before == VoicePhase.incoming) _guide = null;
    if (now != VoicePhase.idle) {
      _endTimer?.cancel();
      _end = null;
    } else if (before != VoicePhase.idle && next?.endReason != null) {
      _showEnd(VoiceEnd(next!.endReason!, wasIncoming: before == VoicePhase.incoming));
    }
    _notify();
  }

  /// Local ends are not news; the rest is told for a while.
  void _showEnd(VoiceEnd end) {
    switch (end.reason) {
      case VoiceEndReason.hungUp || VoiceEndReason.rejected || VoiceEndReason.disconnected:
        return;
      default:
    }
    _end = end;
    _endTimer?.cancel();
    _endTimer = Timer(endNoticeFor, dismissEnd);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _endTimer?.cancel();
    _mutedTimer?.cancel();
    collab?.removeListener(_onRoom);
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// The voice interface of the running client, or null where there is none (or
/// no client has been set, as in a widget under test).
VoiceClient? currentVoiceClient() {
  try {
    return KubeDeskClient.instance.voice;
  } on Error {
    return null;
  }
}

/// The role-swap interface of the running client, or null where there is none.
ControlSwitchAccess? currentControlSwitch() {
  try {
    return KubeDeskClient.instance.controlSwitch;
  } on Error {
    return null;
  }
}
