import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_voice.dart';
import 'collab_avatar.dart';
import 'collab_labels.dart';
import 'collab_palette.dart';
import 'collab_takeover.dart';
import 'follow_ui.dart';
import 'session_collab.dart';
import 'session_follow.dart';
import 'voice_marks.dart';
import 'voice_panel.dart';

/// The list of people on the computer, with what this phone can do about control, about the
/// voice call they may be in, and about following the one who operates.
Future<void> showCollabSheet(
  BuildContext context,
  SessionCollab collab, {
  VoiceLive? voice,
  SessionFollow? follow,
  bool Function()? canJoinVoice,
  VoidCallback? onJoinVoice,
}) => showKdSheet<void>(
  context,
  builder: (_) => CollabSheetBody(
    collab: collab,
    voice: voice,
    follow: follow,
    canJoinVoice: canJoinVoice,
    onJoinVoice: onJoinVoice,
  ),
);

class CollabSheetBody extends StatelessWidget {
  const CollabSheetBody({
    super.key,
    required this.collab,
    this.voice,
    this.follow,
    this.canJoinVoice,
    this.onJoinVoice,
  });

  final SessionCollab collab;

  /// This phone's voice call; null where the session has no voice interface.
  final VoiceLive? voice;

  /// Whether the picture follows the operator; null where the session has no collaboration.
  final SessionFollow? follow;

  /// Whether this phone may join the call of the others: voice is allowed and works.
  final bool Function()? canJoinVoice;

  /// Joins the call. The list is closed first, so that what the call asks for (the
  /// microphone) is not hidden behind it.
  final VoidCallback? onJoinVoice;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: collab,
      builder: (context, _) {
        final roster = collab.roster;
        return Align(
          alignment: Alignment.topCenter,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s20,
                    0,
                    KdTokens.s20,
                    KdTokens.s12,
                  ),
                  child: Semantics(
                    header: true,
                    label: l.collabTitle(roster.length),
                    excludeSemantics: true,
                    child: _Title(
                      name: l.collabTitleName,
                      count: l.collabTitleCount(roster.length),
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(
                      KdTokens.s16,
                      0,
                      KdTokens.s16,
                      KdTokens.s12,
                    ),
                    children: [
                      KdListGroup(
                        children: [
                          for (final person in roster) CollabRow(collab: collab, person: person),
                        ],
                      ),
                      if (collab.multi) ...[
                        VoicePanelSection(
                          collab: collab,
                          voice: voice,
                          canJoin: () => onJoinVoice != null && (canJoinVoice?.call() ?? false),
                          onJoin: () {
                            Navigator.of(context).pop();
                            onJoinVoice?.call();
                          },
                        ),
                        if (follow != null)
                          Padding(
                            padding: const EdgeInsets.only(top: KdTokens.s12),
                            child: FollowPanelRow(follow: follow!),
                          ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    0,
                    KdTokens.s16,
                    KdTokens.s16,
                  ),
                  child: CollabFooter(collab: collab),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "Collaboration · 3 people", with the dot drawn rather than typed: the middle-dot glyph has a
/// different space on each side in different fonts, and the gaps must be the same.
class _Title extends StatelessWidget {
  const _Title({required this.name, required this.count});

  final String name;
  final String count;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final style = Theme.of(context).textTheme.titleLarge!.copyWith(color: t.textPrimary);
    return Row(
      children: [
        Flexible(
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
        const SizedBox(width: KdTokens.s8),
        Container(
          width: 4,
          height: 4,
          decoration: BoxDecoration(color: t.textTertiary, shape: BoxShape.circle),
        ),
        const SizedBox(width: KdTokens.s8),
        Flexible(
          child: Text(count, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
      ],
    );
  }
}

/// One person of the list: avatar, name, system, and what they are doing. Someone
/// who asked this phone for control has Allow and Decline under their name.
class CollabRow extends StatelessWidget {
  const CollabRow({super.key, required this.collab, required this.person});

  final SessionCollab collab;
  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final name = participantName(l, person);
    final isSelf = person.id == collab.selfId;
    final role = roleOf(collab, person);
    final operating = role == CollabRole.operating || role == CollabRole.locked;
    final platform = person.kind == CollaborationParticipantKind.local
        ? null
        : collabPlatformName(l, person.platform);
    final asking = collab.requests.any((p) => p.id == person.id);
    final use = participantUseText(l, person);
    return Semantics(
      container: true,
      label: [
        name,
        if (isSelf) l.collabYou,
        ?platform,
        roleLabel(l, role),
        ?voiceStatusLabel(l, person),
        if (use != null) l.collabUsing(use),
      ].join(', '),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  ParticipantAvatar(
                    participant: person,
                    size: 36,
                    operating: operating,
                    locked: role == CollabRole.locked,
                    gap: t.surface,
                    showVoice: true,
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyLarge!.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: t.textPrimary,
                                ),
                              ),
                            ),
                            if (isSelf) ...[
                              const SizedBox(width: KdTokens.s8),
                              Flexible(child: _YouTag(label: l.collabYou)),
                            ],
                          ],
                        ),
                        if (platform != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Row(
                              children: [
                                Icon(
                                  collabPlatformIcon(person.platform),
                                  size: 14,
                                  color: t.textTertiary,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    platform,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (use != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              l.collabUsing(use),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall!.copyWith(color: t.textSecondary),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  if (person.inVoice) ...[
                    VoiceStatusIcon(person: person),
                    const SizedBox(width: KdTokens.s8),
                  ],
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      RoleChip(person: person, role: role),
                      if (collab.state.canDisconnect(person))
                        TextButton(
                          key: ValueKey('collab-disconnect-${person.id}'),
                          style: TextButton.styleFrom(
                            foregroundColor: t.danger,
                            minimumSize: const Size(48, 44),
                            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
                          ),
                          onPressed: collab.busy
                              ? null
                              : () => unawaited(confirmDisconnect(context, collab, person)),
                          child: Semantics(
                            label: l.collabActionDisconnectFor(name),
                            excludeSemantics: true,
                            child: Text(l.collabActionDisconnect),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (asking)
              Padding(
                padding: const EdgeInsets.only(top: KdTokens.s8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: ValueKey('collab-decline-${person.id}'),
                        onPressed: collab.busy
                            ? null
                            : () => collab.answer(person.id, accept: false),
                        child: Semantics(
                          label: l.collabActionDeclineFor(name),
                          excludeSemantics: true,
                          child: Text(l.collabActionDecline),
                        ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: FilledButton(
                        key: ValueKey('collab-allow-${person.id}'),
                        onPressed: collab.busy
                            ? null
                            : () => collab.answer(person.id, accept: true),
                        child: Semantics(
                          label: l.collabActionAllowFor(name),
                          excludeSemantics: true,
                          child: Text(l.collabActionAllow),
                        ),
                      ),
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

/// Where a person stands in the call, as a small icon: waves while they talk, a microphone
/// while they listen, a struck-through one while they are muted. A long press says it in words.
class VoiceStatusIcon extends StatelessWidget {
  const VoiceStatusIcon({super.key, required this.person});

  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final label = voiceStatusLabel(context.l10n, person);
    if (label == null) return const SizedBox.shrink();
    final Widget icon = switch (person.voiceMark) {
      VoiceMark.muted => Icon(Icons.mic_off_rounded, size: 18, color: t.textSecondary),
      VoiceMark.live when person.talking => VoiceWave(active: true, color: t.success, size: 16),
      _ => Icon(Icons.mic_rounded, size: 18, color: t.success),
    };
    return Tooltip(
      message: label,
      child: SizedBox.square(
        key: ValueKey('voice-status-${person.id}'),
        dimension: 24,
        child: Center(child: ExcludeSemantics(child: icon)),
      ),
    );
  }
}

class _YouTag extends StatelessWidget {
  const _YouTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(
          color: t.accent,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

/// The role of a person as a small pill. Whoever operates (or holds it locked)
/// has their own colour; the others are quiet.
class RoleChip extends StatelessWidget {
  const RoleChip({super.key, required this.person, required this.role});

  final CollaborationParticipant person;
  final CollabRole role;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final look = ParticipantLook.of(person, t.brightness);
    final loud = role == CollabRole.operating || role == CollabRole.locked;
    final asking = role == CollabRole.requesting;
    final Color bg = loud ? look.fill : (asking ? t.warningSoft : t.surfaceSunken);
    final Color fg = loud ? look.on : (asking ? t.warning : t.textSecondary);
    // About two fifths of the row at most, so that a longer word (another language,
    // larger text) never squeezes the name to nothing.
    final room = math.min(MediaQuery.sizeOf(context).width, 560.0) * 0.4;
    return Container(
      key: ValueKey('collab-role-${person.id}'),
      constraints: BoxConstraints(minHeight: 28, maxWidth: room),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
        border: loud
            ? null
            : Border.all(color: asking ? t.warning.withValues(alpha: 0.3) : t.outline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(roleIcon(role), size: 14, color: fg),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              roleLabel(l, role),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// Under the list: the one sentence that fits the situation and, when there is
/// something to do, its buttons.
class CollabFooter extends StatelessWidget {
  const CollabFooter({super.key, required this.collab});

  final SessionCollab collab;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final holder = collab.holder;
    final name = holder == null ? '' : participantName(l, holder);
    final busy = collab.busy;
    if (!collab.canInput) {
      return _Hint(icon: Icons.visibility_outlined, text: l.collabHintViewOnly);
    }
    switch (collab.control) {
      case CollabControl.mine:
        final locked = collab.mineLocked;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Hint(
              icon: locked ? Icons.lock_rounded : Icons.mouse_rounded,
              text: locked ? l.collabHintMineLocked : l.collabHintMine,
            ),
            const SizedBox(height: KdTokens.s12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    key: const ValueKey('collab-lock'),
                    onPressed: busy ? null : () => collab.setLocked(!locked),
                    icon: Icon(
                      locked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
                      size: 18,
                    ),
                    label: Text(
                      locked ? l.collabActionUnlock : l.collabActionLock,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: KdTokens.s8),
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('collab-give-back'),
                    onPressed: busy ? null : collab.giveBack,
                    child: Text(
                      l.collabActionGiveBack,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      case CollabControl.theirs:
        return _Hint(icon: Icons.touch_app_outlined, text: l.collabHintTakeOver);
      case CollabControl.theirsLocked:
        if (collab.iAmRequesting) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Hint(
                key: const ValueKey('collab-waiting'),
                icon: Icons.hourglass_top_rounded,
                text: l.collabActionWaiting(name),
                spinner: true,
              ),
              const SizedBox(height: KdTokens.s12),
              _withTakeOver(
                context,
                OutlinedButton(
                  key: const ValueKey('collab-cancel-request'),
                  onPressed: busy ? null : collab.cancelRequest,
                  child: Semantics(
                    label: l.collabActionCancelRequestFor(name),
                    excludeSemantics: true,
                    child: Text(l.collabActionCancelRequest),
                  ),
                ),
              ),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Hint(icon: Icons.lock_rounded, text: l.collabHintLocked(name)),
            const SizedBox(height: KdTokens.s12),
            _withTakeOver(
              context,
              FilledButton.icon(
                key: const ValueKey('collab-request'),
                onPressed: busy ? null : collab.requestControl,
                icon: const Icon(Icons.front_hand_outlined, size: 18),
                label: Text(l.collabActionRequest, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        );
      case CollabControl.local:
        return _Hint(icon: Icons.desktop_windows_rounded, text: l.collabHintLocal);
      case CollabControl.idle:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Hint(icon: Icons.touch_app_outlined, text: l.collabHintIdle),
            const SizedBox(height: KdTokens.s12),
            FilledButton.icon(
              key: const ValueKey('collab-take'),
              onPressed: busy ? null : collab.requestControl,
              icon: const Icon(Icons.mouse_rounded, size: 18),
              label: Text(l.collabActionTake),
            ),
          ],
        );
    }
  }

  /// [ask] with, next to it, taking over from whoever locked control where this phone may.
  Widget _withTakeOver(BuildContext context, Widget ask) {
    final l = context.l10n;
    final holder = collab.holder;
    if (holder == null || !collab.state.canDisconnect(holder)) return ask;
    return Row(
      children: [
        Expanded(child: ask),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: OutlinedButton(
            key: const ValueKey('collab-take-over'),
            onPressed: collab.busy
                ? null
                : () => unawaited(confirmDisconnect(context, collab, holder, takeOver: true)),
            child: Semantics(
              label: l.collabActionTakeOverFrom(participantName(l, holder)),
              excludeSemantics: true,
              child: Text(l.collabActionTakeOver),
            ),
          ),
        ),
      ],
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({super.key, required this.icon, required this.text, this.spinner = false});

  final IconData icon;
  final String text;
  final bool spinner;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s12),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: spinner
                  ? SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: t.textSecondary),
                    )
                  : Icon(icon, size: 18, color: t.textSecondary),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
