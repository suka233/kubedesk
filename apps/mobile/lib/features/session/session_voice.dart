import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/session_collab.dart';
import '../collab/voice_marks.dart';
import 'session_assist.dart';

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
/// Whether the computer muted this phone's microphone is not read from the call: the room
/// ([collab]) says so with a flag of its own on this phone's entry, which stays until this
/// phone unmutes or mutes itself.
class VoiceLive extends ChangeNotifier {
  VoiceLive(this.session, {this.endNoticeFor = const Duration(seconds: 8), this.collab})
    : _state = session.state {
    final now = VoiceLive.clock();
    if (_state?.phase == VoicePhase.active) _activeSince = now;
    if (_state?.phase == VoicePhase.incoming) _ringingSince = now;
    _sub = session.changes.listen(_apply);
    _hostMuted = _flagged;
    collab?.addListener(_onRoom);
    unawaited(refresh());
  }

  /// How long an incoming call rings before the core gives up on it.
  static const Duration ringDuration = Duration(seconds: 30);

  /// How long the note that the computer muted this phone's microphone stays.
  static const Duration mutedNoteFor = Duration(seconds: 8);

  /// Where the time comes from; tests move it by hand.
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  final VoiceSession session;

  /// The other people on the computer; null where the session has no collaboration.
  final SessionCollab? collab;

  /// How long the line about a finished call stays.
  final Duration endNoticeFor;

  late final StreamSubscription<VoiceCallState?> _sub;
  VoiceCallState? _state;
  DateTime? _activeSince;
  DateTime? _ringingSince;
  VoiceEnd? _end;
  Timer? _endTimer;
  VoiceMicGuide? _guide;
  Future<void> Function()? _afterGuide;
  bool _working = false;
  bool _disposed = false;
  bool _hostMuted = false;
  bool _mutedByHost = false;
  Timer? _mutedTimer;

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

  /// The computer muted this phone's microphone a moment ago: a note with a way to unmute is
  /// worth showing. It goes after [mutedNoteFor] or when the person hides it, and when the
  /// computer's mute no longer holds (this phone unmuted or muted itself, or left the call);
  /// it comes once for each mute.
  bool get mutedByHost => _mutedByHost;

  /// What to do about the microphone first; null while nothing is in the way.
  VoiceMicGuide? get guide => _guide;

  /// The call, or what became of it, or the microphone question, has a notice
  /// to show.
  bool get noticeShown => ringingOut || ringingIn || connecting || _end != null || _guide != null;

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
      if (!_isMicrophoneDenied(error)) rethrow;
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

  static bool _isMicrophoneDenied(Object error) =>
      error is KdError && error.code == 'microphone_permission_denied';

  Future<void> reject() => _run(() => session.reject(_callId));

  Future<void> hangUp() => _run(() => session.hangUp(_callId));

  Future<void> toggleMute() => _run(() => session.setMuted(_callId, !localMuted));

  /// Hides the note about the mute by the computer.
  void dismissMutedNote() {
    _mutedTimer?.cancel();
    if (!_mutedByHost) return;
    _mutedByHost = false;
    _notify();
  }

  /// The room says the computer's mute is in effect on this phone.
  bool get _flagged => collab?.self?.voiceMutedByHost ?? false;

  void _onRoom() {
    final flagged = _flagged;
    if (flagged == _hostMuted) return;
    _hostMuted = flagged;
    _mutedTimer?.cancel();
    _mutedByHost = flagged;
    if (flagged) _mutedTimer = Timer(mutedNoteFor, dismissMutedNote);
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
    final at = VoiceLive.clock();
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

/// What [openMicrophoneSettings] does; tests replace it.
@visibleForTesting
Future<bool> Function() microphoneSettingsOpener = _openWithPlugin;

/// Opens the settings page of this app, where the microphone is allowed. Only
/// Android has a way to; elsewhere this is false and the words say where to go.
Future<bool> openMicrophoneSettings() => microphoneSettingsOpener();

Future<bool> _openWithPlugin() async {
  if (defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    await KdTexture.openSettings('microphone');
    return true;
  } on Object {
    return false;
  }
}

/// Opens the settings; tells when that did not work, because the person then
/// has to find them themselves.
Future<void> openMicrophoneSettingsWithNotice(BuildContext context) async {
  final opened = await openMicrophoneSettings();
  if (!opened && context.mounted) showKdToast(context, context.l10n.sessionVoiceMicSettingsFailed);
}

/// A short sentence for a call that could not be placed or answered.
String voiceErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case 'permission_denied':
        return l.sessionVoiceErrPermission;
      case 'voice_busy':
        return l.sessionVoiceErrBusy;
      case 'unavailable':
        return l.sessionVoiceErrUnavailable;
    }
  }
  return l.sessionVoiceErrGeneric;
}

/// What a finished call says, in words for the person on this side.
String voiceEndText(AppLocalizations l, VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerRejected => l.sessionVoiceEndPeerRejected,
  VoiceEndReason.timeout => end.wasIncoming ? l.sessionVoiceEndMissed : l.sessionVoiceEndNoAnswer,
  VoiceEndReason.peerHungUp => l.sessionVoiceEndPeerHungUp,
  VoiceEndReason.busy => l.sessionVoiceEndBusy,
  VoiceEndReason.peerMicrophonePermissionDenied => l.sessionVoiceEndPeerMic,
  VoiceEndReason.microphonePermissionDenied => l.sessionVoiceEndMicDenied,
  VoiceEndReason.revoked => l.sessionVoiceEndRevoked,
  VoiceEndReason.unavailable => l.sessionVoiceEndUnavailable,
  VoiceEndReason.mediaError => l.sessionVoiceEndMedia,
  VoiceEndReason.rejected ||
  VoiceEndReason.hungUp ||
  VoiceEndReason.disconnected => l.sessionVoiceHangUp,
};

/// How serious a finished call is: a call that nobody picked up is a plain
/// fact, a missing permission needs something done.
KdTone voiceEndTone(VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerHungUp => KdTone.neutral,
  VoiceEndReason.peerRejected || VoiceEndReason.timeout || VoiceEndReason.busy => KdTone.warning,
  _ => KdTone.danger,
};

IconData voiceEndIcon(VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerHungUp => Icons.call_end_rounded,
  VoiceEndReason.peerRejected => Icons.phone_disabled_rounded,
  VoiceEndReason.timeout =>
    end.wasIncoming ? Icons.phone_missed_rounded : Icons.phone_disabled_rounded,
  VoiceEndReason.busy => Icons.phone_paused_rounded,
  VoiceEndReason.peerMicrophonePermissionDenied ||
  VoiceEndReason.microphonePermissionDenied => Icons.mic_off_rounded,
  _ => Icons.error_outline_rounded,
};

/// Runs a voice action; a failure is a toast with the reason. The microphone not
/// being allowed is no failure here: [VoiceLive.guide] says what to do about it.
Future<bool> runVoiceAction(
  BuildContext context,
  Future<Object?> Function() action,
) async {
  try {
    await action();
    return true;
  } on Object catch (error) {
    if (context.mounted) showKdToast(context, voiceErrorText(context.l10n, error));
    return false;
  }
}

/// How long a call has lasted, `mm:ss`, counted by a timer of its own while it
/// is on screen.
class VoiceElapsed extends StatefulWidget {
  const VoiceElapsed({super.key, required this.live, this.style});

  final VoiceLive live;
  final TextStyle? style;

  @override
  State<VoiceElapsed> createState() => _VoiceElapsedState();
}

class _VoiceElapsedState extends State<VoiceElapsed> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = widget.live.elapsed(VoiceLive.clock()).inSeconds;
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return Text(
      h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}',
      key: const ValueKey('voice-elapsed'),
      style: (widget.style ?? Theme.of(context).textTheme.bodySmall)?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// The call at the top of the picture, as long as there is something to tell:
/// who is calling, with Answer and Decline; that the call is being placed; the
/// call itself with how long it lasts, Mute and Hang up; or how it ended. The
/// microphone question comes here too. It takes taps, unlike the other notices
/// of the page.
///
/// While several people are on the computer it also tells about the call they are in:
/// an offer to join while somebody else is in it and this phone is not, the number of
/// people in the call this phone has joined (its hang-up button then says "Leave voice"),
/// and a note when the computer muted this phone's microphone.
class VoiceNotice extends StatelessWidget {
  const VoiceNotice({
    super.key,
    required this.live,
    required this.peerName,
    this.collab,
    this.canJoin,
    this.onJoin,
  });

  final VoiceLive live;
  final String peerName;

  /// The other people on the computer; null where the session has no collaboration.
  final SessionCollab? collab;

  /// Whether this phone may join a call that is going on (voice is allowed and works).
  final bool Function()? canJoin;

  /// Joins the call of the others.
  final VoidCallback? onJoin;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([live, ?collab]),
    builder: (context, _) {
      final group = collab?.multi ?? false;
      final offer =
          group &&
          collab!.othersInVoice &&
          live.idle &&
          !live.noticeShown &&
          !live.working &&
          onJoin != null &&
          (canJoin?.call() ?? false);
      final shown = live.noticeShown || live.active || offer;
      final end = live.end;
      final kind = live.guide != null
          ? 'guide-${live.guide!.name}'
          : end != null
          ? 'end-${end.reason.code}'
          : offer
          ? 'join'
          : live.phase.name;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: KdTokens.medium,
            child: shown
                ? Padding(
                    key: ValueKey('session-voice-notice-$kind'),
                    padding: const EdgeInsets.only(top: KdTokens.s8),
                    child: offer
                        ? VoiceJoinCard(collab: collab!, onJoin: onJoin!)
                        : _Card(live: live, peerName: peerName, collab: collab),
                  )
                : const SizedBox(key: ValueKey('session-voice-notice-none')),
          ),
          if (live.mutedByHost)
            Padding(
              key: const ValueKey('voice-muted-note'),
              padding: const EdgeInsets.only(top: KdTokens.s8),
              child: _MutedByHostCard(live: live),
            ),
        ],
      );
    },
  );
}

/// "Voice in progress, 3 people": a tap joins the call. Shown while others talk to each
/// other and this phone is not part of it.
class VoiceJoinCard extends StatelessWidget {
  const VoiceJoinCard({super.key, required this.collab, required this.onJoin});

  final SessionCollab collab;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final count = collab.voiceCount;
    final hint = l.voiceGroupJoinHint(count);
    final big = MediaQuery.textScalerOf(context).scale(14) > 17;
    final icon = Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
      child: Icon(Icons.mic_rounded, size: 18, color: t.accent),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            // The words and the number of people are what the offer says: they take the lines
            // they need on a small screen with large text, and are not cut.
            Flexible(
              child: Text(
                l.voiceGroupActive,
                style: text.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            VoiceWave(active: collab.anyoneTalking, color: t.accent, size: 14),
          ],
        ),
        Text(
          l.voiceGroupCount(count),
          key: const ValueKey('voice-join-count'),
          style: text.bodySmall!.copyWith(color: t.textSecondary),
        ),
      ],
    );
    Widget pill() => Container(
      constraints: const BoxConstraints(minHeight: 36),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(99)),
      child: Text(
        l.voiceGroupJoin,
        textAlign: TextAlign.center,
        style: text.labelLarge!.copyWith(color: t.onAccent),
      ),
    );
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      decoration: BoxDecoration(
        color: t.surfaceRaised.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.accent.withValues(alpha: 0.45)),
      ),
      child: Semantics(
        button: true,
        liveRegion: true,
        label: hint,
        excludeSemantics: true,
        onTap: onJoin,
        child: Tooltip(
          message: hint,
          child: InkWell(
            key: const ValueKey('voice-join'),
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            onTap: onJoin,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s12,
                  KdTokens.s8,
                  KdTokens.s8,
                  KdTokens.s8,
                ),
                // Big text or a narrow screen: the button goes under the words, whole.
                child: LayoutBuilder(
                  builder: (context, box) {
                    if (big || box.maxWidth < 270) {
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              icon,
                              const SizedBox(width: KdTokens.s12),
                              Expanded(child: words),
                            ],
                          ),
                          const SizedBox(height: KdTokens.s8),
                          Padding(
                            padding: const EdgeInsets.only(right: KdTokens.s4),
                            child: pill(),
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        icon,
                        const SizedBox(width: KdTokens.s12),
                        Expanded(child: words),
                        const SizedBox(width: KdTokens.s8),
                        Flexible(flex: 0, child: pill()),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The computer muted this phone's microphone: a note with the way to unmute. Not red and not
/// a warning, because nothing went wrong.
class _MutedByHostCard extends StatelessWidget {
  const _MutedByHostCard({required this.live});

  final VoiceLive live;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
      decoration: BoxDecoration(
        color: t.surfaceRaised.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.accent.withValues(alpha: 0.45)),
      ),
      child: Semantics(
        container: true,
        liveRegion: true,
        label: l.voiceGroupMutedByHost,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Icon(Icons.mic_off_rounded, size: 20, color: t.accent),
              const SizedBox(width: 10),
              Expanded(
                child: ExcludeSemantics(
                  child: Text(
                    l.voiceGroupMutedByHost,
                    style: text.labelLarge!.copyWith(color: t.textPrimary),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                key: const ValueKey('voice-muted-unmute'),
                onPressed: live.working
                    ? null
                    : () {
                        live.dismissMutedNote();
                        unawaited(runVoiceAction(context, live.toggleMute));
                      },
                style: TextButton.styleFrom(
                  foregroundColor: t.accent,
                  minimumSize: const Size(64, 44),
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                ),
                child: Text(l.voiceGroupUnmute),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.live, required this.peerName, this.collab});

  final VoiceLive live;
  final String peerName;
  final SessionCollab? collab;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final end = live.end;
    final tone = live.guide == VoiceMicGuide.denied
        ? KdTone.warning
        : live.guide != null
        ? KdTone.accent
        : end != null
        ? voiceEndTone(end)
        : live.active
        ? KdTone.success
        : KdTone.accent;
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: t.surfaceRaised.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: tone.foreground(t).withValues(alpha: 0.45)),
      ),
      child: _Body(live: live, peerName: peerName, collab: collab),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.live, required this.peerName, this.collab});

  final VoiceLive live;
  final String peerName;
  final SessionCollab? collab;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;

    Widget lead(Widget leading, String title, {Widget? sub, List<Widget> actions = const []}) =>
        Semantics(
          container: true,
          liveRegion: true,
          label: title,
          child: Row(
            children: [
              SizedBox(width: 22, height: 22, child: Center(child: leading)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Whom the call is with is part of what it says: it takes the lines it needs.
                    Text(title, style: text.labelLarge!.copyWith(color: t.textPrimary)),
                    ?sub,
                  ],
                ),
              ),
              for (final action in actions) ...[const SizedBox(width: 6), action],
            ],
          ),
        );

    Widget spinner() => SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2.2, color: t.accent),
    );

    Widget round(
      Key key,
      IconData icon,
      String label,
      Color? background,
      VoidCallback? onTap, {
      Color? foreground,
    }) => Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        enabled: onTap != null,
        excludeSemantics: true,
        child: Material(
          color: onTap == null
              ? (background ?? t.surfaceSunken).withValues(alpha: 0.5)
              : (background ?? t.surfaceSunken),
          shape: const CircleBorder(),
          child: InkWell(
            key: key,
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(icon, size: 22, color: foreground ?? t.textPrimary),
            ),
          ),
        ),
      ),
    );

    final onDanger = t.isDark ? const Color(0xFF2A0A12) : Colors.white;
    Future<void> run(Future<Object?> Function() action) async {
      await runVoiceAction(context, action);
    }

    if (live.guide case final guide?) {
      final explain = guide == VoiceMicGuide.explain;
      final title = explain ? l.sessionVoiceMicExplainTitle : l.sessionVoiceMicDeniedTitle;
      final body = explain
          ? l.sessionVoiceMicExplainBody
          : defaultTargetPlatform == TargetPlatform.iOS
          ? l.sessionVoiceMicDeniedBodyIos
          : l.sessionVoiceMicDeniedBodyAndroid;
      // Only Android has a settings page to open; elsewhere the words say where.
      final canOpen = defaultTargetPlatform == TargetPlatform.android;
      return Semantics(
        container: true,
        liveRegion: true,
        label: title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  explain ? Icons.mic_none_rounded : Icons.mic_off_rounded,
                  size: 22,
                  color: explain ? t.accent : t.warning,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelLarge!.copyWith(color: t.textPrimary),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 32, top: 4),
              child: Text(body, style: text.bodySmall!.copyWith(color: t.textSecondary)),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              runSpacing: 4,
              children: [
                TextButton(
                  key: const ValueKey('voice-mic-dismiss'),
                  onPressed: live.dismissGuide,
                  child: Text(explain ? l.sessionVoiceMicNotNow : l.actionClose),
                ),
                if (explain)
                  FilledButton(
                    key: const ValueKey('voice-mic-continue'),
                    onPressed: () => unawaited(run(live.continueGuide)),
                    child: Text(l.sessionVoiceMicContinue),
                  )
                else if (canOpen)
                  FilledButton(
                    key: const ValueKey('voice-mic-open-settings'),
                    onPressed: () => unawaited(openMicrophoneSettingsWithNotice(context)),
                    child: Text(l.sessionVoiceMicOpenSettings),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    if (live.ringingIn) {
      final title = l.sessionVoiceIncoming(peerName);
      return Semantics(
        container: true,
        liveRegion: true,
        label: title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.ring_volume_rounded, size: 22, color: t.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelLarge!.copyWith(color: t.textPrimary),
                  ),
                ),
              ],
            ),
            _Countdown(live: live),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('voice-decline'),
                    onPressed: live.working ? null : () => unawaited(run(live.reject)),
                    child: Text(l.sessionVoiceDecline),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('voice-answer'),
                    style: FilledButton.styleFrom(
                      backgroundColor: t.success,
                      foregroundColor: t.isDark ? const Color(0xFF06241A) : Colors.white,
                    ),
                    onPressed: live.working ? null : () => unawaited(run(live.pickUp)),
                    child: Text(l.sessionVoiceAnswer),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
    Widget hangUp(String label) => round(
      const ValueKey('voice-hang-up'),
      Icons.call_end_rounded,
      label,
      t.danger,
      live.working ? null : () => unawaited(run(live.hangUp)),
      foreground: onDanger,
    );
    if (live.ringingOut) {
      return lead(
        spinner(),
        l.sessionVoiceCalling(peerName),
        actions: [hangUp(l.sessionVoiceCancelCall)],
      );
    }
    if (live.connecting) {
      return lead(spinner(), l.sessionVoiceConnecting, actions: [hangUp(l.sessionVoiceHangUp)]);
    }
    if (live.active) {
      // With several people on the computer the call is theirs: how many are in it, and
      // the button leaves it for this phone only.
      final group = collab?.multi ?? false;
      final note = live.localMuted
          ? l.sessionVoiceYouMuted
          : live.peerMuted
          ? l.sessionVoicePeerMuted
          : null;
      // The time, the number of people and the words about the mute are what the call says:
      // each is drawn whole. What does not fit beside the time goes on a line of its own.
      final facts = text.bodySmall!.copyWith(color: t.textSecondary);
      final noteStyle = text.bodySmall!.copyWith(color: t.warning, fontSize: 12);
      final elapsed = VoiceElapsed(live: live, style: facts);
      Widget details() {
        if (!group) {
          // The words about the mute share the line with the time, as ever, when there is room.
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              elapsed,
              if (note != null) Text(note, style: noteStyle),
            ],
          );
        }
        final count = Text(
          l.voiceGroupCount(collab!.voiceCount),
          key: const ValueKey('voice-group-count'),
          style: facts,
        );
        return LayoutBuilder(
          builder: (context, box) {
            double width(String value) {
              final painter = TextPainter(
                text: TextSpan(text: value, style: facts),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              return painter.width;
            }

            // The widest time the clock shows, a dot with its gaps, and the number of people.
            final beside =
                width('00:00:00') + 19 + width(l.voiceGroupCount(collab!.voiceCount)) + 1;
            final dot = Container(
              width: 3,
              height: 3,
              decoration: BoxDecoration(color: t.textTertiary, shape: BoxShape.circle),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (beside <= box.maxWidth)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      elapsed,
                      const SizedBox(width: 8),
                      dot,
                      const SizedBox(width: 8),
                      count,
                    ],
                  )
                else ...[
                  elapsed,
                  count,
                ],
                if (note != null) Text(note, style: noteStyle),
              ],
            );
          },
        );
      }

      return lead(
        const KdStatusDot(tone: KdTone.success, size: 9),
        l.sessionVoiceInCallWith(peerName),
        sub: Padding(padding: const EdgeInsets.only(top: 2), child: details()),
        actions: [
          round(
            const ValueKey('voice-mute'),
            live.localMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
            live.localMuted ? l.sessionVoiceUnmute : l.sessionVoiceMute,
            live.localMuted ? t.accentSoft : null,
            live.working ? null : () => unawaited(run(live.toggleMute)),
            foreground: live.localMuted ? t.accent : null,
          ),
          hangUp(group ? l.voiceGroupLeave : l.sessionVoiceHangUp),
        ],
      );
    }
    if (live.end case final end?) {
      final message = voiceEndText(l, end);
      final tone = voiceEndTone(end);
      return lead(
        Icon(voiceEndIcon(end), size: 20, color: tone.foreground(t)),
        message,
        sub: voiceEndNeedsSettings(end) && defaultTargetPlatform == TargetPlatform.android
            ? Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('voice-end-open-settings'),
                  onPressed: () => unawaited(openMicrophoneSettingsWithNotice(context)),
                  child: Text(l.sessionVoiceMicOpenSettings),
                ),
              )
            : null,
        actions: [
          round(
            const ValueKey('voice-end-dismiss'),
            Icons.close_rounded,
            l.actionClose,
            null,
            live.dismissEnd,
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

/// The end that is about this phone's microphone: it comes with a way to the
/// settings.
bool voiceEndNeedsSettings(VoiceEnd end) => end.reason == VoiceEndReason.microphonePermissionDenied;

class _Countdown extends StatefulWidget {
  const _Countdown({required this.live});

  final VoiceLive live;

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.live.ringSecondsLeft(VoiceLive.clock());
    if (left <= 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 32, top: 2),
      child: Text(
        context.l10n.sessionVoiceIncomingCountdown(left),
        key: const ValueKey('voice-countdown'),
        style: Theme.of(
          context,
        ).textTheme.bodySmall!.copyWith(color: context.kd.textSecondary, fontSize: 12),
      ),
    );
  }
}

/// The row of the options sheet that places a call. It is there only while the
/// other side supports voice and this session may use it, and it says that the
/// remote audio is a different thing.
///
/// While several people are on the computer and others are in a call, the row says that the
/// call is going on and how many are in it, and a tap joins.
class VoiceRow extends StatelessWidget {
  const VoiceRow({
    super.key,
    required this.live,
    required this.onStart,
    this.blockedWhy,
    this.collab,
  });

  final VoiceLive live;

  /// The other people on the computer; null where the session has no collaboration.
  final SessionCollab? collab;

  /// Why a call cannot be placed in the Windows session that is selected, or
  /// null when it can. The row stays, greyed out, and says why.
  final String? blockedWhy;

  /// Places the call; the sheet closes first.
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([live, ?collab]),
      builder: (context, _) {
        final enabled = live.idle && !live.working && live.guide == null && blockedWhy == null;
        final join = enabled && (collab?.othersInVoice ?? false);
        return Dimmed(
          dimmed: !enabled,
          child: KdNavRow(
            key: const ValueKey('session-voice-entry'),
            icon: join ? Icons.mic_rounded : Icons.mic_outlined,
            tone: join ? KdTone.accent : KdTone.neutral,
            title: join ? l.voiceGroupActive : l.sessionVoiceEntry,
            subtitle:
                blockedWhy ??
                (join
                    ? l.voiceGroupJoinHint(collab!.voiceCount)
                    : enabled
                    ? l.sessionVoiceEntryHint
                    : l.sessionVoiceEntryBusy),
            onTap: enabled ? onStart : null,
          ),
        );
      },
    );
  }
}
