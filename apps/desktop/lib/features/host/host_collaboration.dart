import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import '../voice/voice_live.dart' show VoiceLive, VoiceMicGuide;

/// A controller seen from the roster of its desktop.
typedef HostSlot = ({HostCollaborationDesktop desktop, CollaborationParticipant person});

/// Who controls this computer from where, and who of them has the mouse, as the
/// person sitting here sees it. One per client, shared by the card, the control
/// window and the banner so that they never disagree.
///
/// It is silent while at most one controller is connected: every reader asks
/// for the desktops "with several" and gets none.
class HostCollaboration extends ChangeNotifier {
  HostCollaboration._(this.access, this._voice) {
    // The stream ends with the client; nothing else has to cancel it.
    access.changes.listen(_onChanges);
  }

  static final Expando<HostCollaboration> _all = Expando('HostCollaboration');

  /// The collaboration of [client], made on first use; null for a client that
  /// has none.
  static HostCollaboration? of(KubeDeskClient client) {
    final existing = _all[client];
    if (existing != null) return existing;
    final access = client.hostCollaboration;
    if (access == null) return null;
    return _all[client] = HostCollaboration._(access, client.voice);
  }

  final HostCollaborationAccess access;

  /// Where the question about the microphone is put to; null where the client has
  /// no voice, and the core then reports a refused microphone itself.
  final VoiceClient? _voice;
  final Set<String> _joining = {};
  final Map<String, VoiceMicGuide> _guides = {};

  void _onChanges(List<HostCollaborationDesktop> desktops) {
    // The question is about getting into a call that goes on: it ends with the
    // call, and once this computer is in.
    _guides.removeWhere((id, _) {
      final state = desktops.where((d) => d.id == id).firstOrNull?.state;
      return state == null || !state.voiceActive || (state.byId(0)?.inVoice ?? false);
    });
    notifyListeners();
  }

  /// The desktops that have several controllers, in the order they are reported.
  List<HostCollaborationDesktop> get shared => [
    for (final desktop in access.desktops)
      if (desktop.state.multi) desktop,
  ];

  /// The first desktop with several controllers: what the small window tells.
  HostCollaborationDesktop? get firstShared => shared.firstOrNull;

  /// The desktop of the session [sessionId] and the person it belongs to, while
  /// that desktop has several controllers.
  HostSlot? slotOf(String sessionId) {
    for (final desktop in shared) {
      for (final entry in desktop.sessions.entries) {
        if (entry.value != sessionId) continue;
        final person = desktop.state.byId(entry.key);
        if (person != null) return (desktop: desktop, person: person);
      }
    }
    return null;
  }

  Future<bool> _run(Future<void> Function() call) async {
    try {
      await call();
      return true;
    } on Object {
      return false;
    }
  }

  /// Takes control back to this computer.
  Future<bool> reclaim(String desktopId) => _run(() => access.reclaim(desktopId));

  /// Lets the one who holds control keep it as before, without the lock.
  Future<bool> unlock(String desktopId) => _run(() => access.unlock(desktopId));

  /// Hands control to [participantId].
  Future<bool> transfer(String desktopId, int participantId) =>
      _run(() => access.transfer(desktopId, participantId));

  /// Every desktop that has controllers, with or without several of them.
  List<HostCollaborationDesktop> get desktops => access.desktops;

  /// Turns off the microphone of the controller [participantId] in the voice
  /// call; they can turn it on again themselves.
  Future<bool> muteVoice(String desktopId, int participantId) =>
      _run(() => access.muteVoiceParticipant(desktopId, participantId));

  /// Mutes or unmutes the microphone of the person at this computer.
  Future<bool> setLocalVoiceMuted(String desktopId, bool muted) =>
      _run(() => access.setLocalVoiceMuted(desktopId, muted));

  /// The person at this computer leaves the voice call; it goes on without them.
  Future<bool> leaveLocalVoice(String desktopId) => _run(() => access.leaveLocalVoice(desktopId));

  /// This computer is being put into the voice call of [desktopId], which goes on
  /// without it.
  bool joining(String desktopId) => _joining.contains(desktopId);

  /// What to do about the microphone before this computer can join the call of
  /// [desktopId]; null while nothing is in the way.
  VoiceMicGuide? guideOf(String desktopId) => _guides[desktopId];

  /// Puts this computer into the voice call that goes on in [desktopId], after
  /// the microphone is sorted out. Returns whether it joined; false means the
  /// microphone has to be dealt with first (see [guideOf]), or a join is under way.
  /// Throws the bridge's error when it cannot join, whose code says why.
  Future<bool> joinLocalVoice(String desktopId) async {
    if (_joining.contains(desktopId) || _guides.containsKey(desktopId)) return false;
    MicrophonePermission status;
    try {
      status = await _voice?.microphonePermission() ?? MicrophonePermission.unknown;
    } on Object {
      // Not told: the core reports a missing permission itself.
      status = MicrophonePermission.unknown;
    }
    switch (status) {
      case MicrophonePermission.denied:
        _setGuide(desktopId, VoiceMicGuide.denied);
        return false;
      case MicrophonePermission.notDetermined:
        _setGuide(desktopId, VoiceMicGuide.explain);
        return false;
      case MicrophonePermission.granted ||
          MicrophonePermission.unknown ||
          MicrophonePermission.unsupported:
        return _enter(desktopId);
    }
  }

  /// The person understood why the microphone is needed: ask the system, and join
  /// when it is allowed. Like [joinLocalVoice], it throws when joining failed.
  Future<bool> continueJoinGuide(String desktopId) async {
    if (_guides[desktopId] != VoiceMicGuide.explain || _joining.contains(desktopId)) return false;
    return _enter(desktopId, askSystem: true);
  }

  /// Puts the microphone question away; nothing was begun.
  void dismissJoinGuide(String desktopId) => _setGuide(desktopId, null);

  /// The question stays up while the system is asked and the core joins, so that
  /// the button the person pressed is still there to tell them if it failed.
  Future<bool> _enter(String desktopId, {bool askSystem = false}) async {
    _joining.add(desktopId);
    notifyListeners();
    // The question left up when this does not end in a join.
    VoiceMicGuide? left;
    try {
      if (askSystem) {
        MicrophonePermission after;
        try {
          after = await _voice?.requestMicrophonePermission() ?? MicrophonePermission.unknown;
        } on Object {
          after = MicrophonePermission.denied;
        }
        if (after == MicrophonePermission.denied || after == MicrophonePermission.notDetermined) {
          left = VoiceMicGuide.denied;
          return false;
        }
      }
      await access.joinLocalVoice(desktopId);
      return true;
    } on Object catch (error) {
      // A microphone the core refuses leads to the question, not to an error.
      if (!VoiceLive.isMicrophoneDenied(error)) rethrow;
      left = VoiceMicGuide.denied;
      return false;
    } finally {
      _joining.remove(desktopId);
      if (left == null) {
        _guides.remove(desktopId);
      } else {
        _guides[desktopId] = left;
      }
      notifyListeners();
    }
  }

  void _setGuide(String desktopId, VoiceMicGuide? guide) {
    if (guide == null) {
      if (_guides.remove(desktopId) == null) return;
    } else {
      _guides[desktopId] = guide;
    }
    notifyListeners();
  }
}

/// The sentence that says how control stands on a desktop with several
/// controllers: who operates. How many there are is [hostCollaborationCount].
String hostCollaborationText(AppLocalizations l, CollaborationState state) {
  if (state.mode == CollaborationMode.local || state.localOperating) {
    return l.hostCollabStatusLocal;
  }
  final operator = state.holder;
  if (operator == null) return l.hostCollabStatusIdle;
  final name = participantName(l, operator);
  return state.locked ? l.hostCollabStatusLocked(name) : l.hostCollabStatusOperating(name);
}

/// "3 connected": the less important half of the line.
String hostCollaborationCount(AppLocalizations l, CollaborationState state) =>
    l.hostCollabCount(state.connectedCount);

/// The small label that says what a controller is: operating, locked,
/// watching, an agent.
class HostRoleChip extends StatelessWidget {
  const HostRoleChip({super.key, required this.person, required this.role});

  final CollaborationParticipant person;
  final ParticipantRole role;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final style = ParticipantStyle.of(context, person);
    final strong =
        role == ParticipantRole.operating ||
        role == ParticipantRole.locked ||
        role == ParticipantRole.agentOperating;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: style.wash(t.surface, strong ? 0.2 : 0.1),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (role == ParticipantRole.locked) ...[
            Icon(Icons.lock_rounded, size: 11, color: t.textPrimary),
            const SizedBox(width: 4),
          ] else ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(shape: BoxShape.circle, color: style.fill),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              participantRoleText(context.l10n, role),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: t.textPrimary,
                fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Who of several controllers operates, and how many there are, with their
/// avatars. Two lines, so that neither is cut where the room is narrow: who
/// operates on top, the count under it. With [onReclaim] it has a button to take
/// the control back, while a controller has it.
class HostCollaborationLine extends StatelessWidget {
  const HostCollaborationLine({
    super.key,
    required this.desktop,
    this.onReclaim,
    this.framed = false,
  });

  final HostCollaborationDesktop desktop;

  /// Takes control back to this computer; the line has no button without it.
  final VoidCallback? onReclaim;

  /// Sits in a light box of its own.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = desktop.state;
    final who = hostCollaborationText(l, state);
    final count = hostCollaborationCount(l, state);
    final operator = state.holder;
    final remoteOperates =
        operator != null &&
        operator.kind != CollaborationParticipantKind.local &&
        !state.localOperating;
    final line = Row(
      children: [
        ParticipantStack(
          key: const ValueKey('host-collab-stack'),
          people: state.connected.toList(),
          operatingId: remoteOperates ? operator.id : null,
          size: 20,
          limit: 4,
          surface: framed ? t.surfaceSunken : null,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                who,
                key: const ValueKey('host-collab-text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge!.copyWith(color: t.textPrimary),
              ),
              Text(
                count,
                key: const ValueKey('host-collab-count'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textSecondary),
              ),
            ],
          ),
        ),
        if (onReclaim != null && remoteOperates) ...[
          const SizedBox(width: 8),
          Tooltip(
            message: l.hostCollabReclaimTip,
            child: FilledButton.tonal(
              key: const ValueKey('host-collab-reclaim'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onReclaim,
              child: Text(l.hostCollabReclaim),
            ),
          ),
        ],
      ],
    );
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$who, $count',
      child: framed
          ? Container(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              constraints: const BoxConstraints(minHeight: 48),
              decoration: BoxDecoration(
                color: t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: line,
            )
          : line,
    );
  }
}

/// What the person here can do about one controller of a desktop with several:
/// hand control to them, or take it back from them, or lift its lock.
class HostRowActions extends StatelessWidget {
  const HostRowActions({super.key, required this.collaboration, required this.slot});

  final HostCollaboration collaboration;
  final HostSlot slot;

  Future<void> _run(BuildContext context, Future<bool> Function() action) async {
    final ok = await action();
    if (!ok && context.mounted) showKdToast(context, context.l10n.hostCollabActionFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final desktop = slot.desktop;
    final state = desktop.state;
    final person = slot.person;
    final holds = state.holderId == person.id && !state.localOperating;
    final name = participantName(l, person);
    ButtonStyle small() => OutlinedButton.styleFrom(
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      visualDensity: VisualDensity.compact,
    );
    if (holds) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (state.locked)
              Tooltip(
                message: l.hostCollabUnlockTip,
                child: OutlinedButton(
                  key: ValueKey('host-collab-unlock-${person.id}'),
                  style: small(),
                  onPressed: () => _run(context, () => collaboration.unlock(desktop.id)),
                  child: Text(l.hostCollabUnlock),
                ),
              ),
            Tooltip(
              message: l.hostCollabReclaimTip,
              child: FilledButton.tonal(
                key: ValueKey('host-collab-reclaim-${person.id}'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _run(context, () => collaboration.reclaim(desktop.id)),
                child: Text(l.hostCollabReclaim),
              ),
            ),
          ],
        ),
      );
    }
    final allowed = person.canInput;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Tooltip(
        message: allowed ? l.hostCollabTransferTip(name) : l.hostCollabTransferNoInput,
        child: OutlinedButton(
          key: ValueKey('host-collab-transfer-${person.id}'),
          style: small(),
          onPressed: allowed
              ? () => _run(context, () => collaboration.transfer(desktop.id, person.id))
              : null,
          child: Text(l.hostCollabTransfer),
        ),
      ),
    );
  }
}

/// "Mia and Ben are already controlling this computer", on the window that asks
/// whether to let one more in.
class HostOnlineNote extends StatelessWidget {
  const HostOnlineNote({super.key, required this.online});

  final List<OnlineCollaborationParticipant> online;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final names = [for (final p in online) p.displayName];
    final text = switch (names.length) {
      1 => l.hostCollabOnlineOne(names[0]),
      2 => l.hostCollabOnlineTwo(names[0], names[1]),
      _ => l.hostCollabOnlineMany(names[0], names[1], names.length - 2),
    };
    return Semantics(
      container: true,
      label: '$text. ${l.hostCollabOnlineHint}',
      child: Container(
        key: const ValueKey('host-online-note'),
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          color: t.warningSoft,
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.warning.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.groups_rounded, size: 22, color: t.warning),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text,
                    style: Theme.of(context).textTheme.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l.hostCollabOnlineHint,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
