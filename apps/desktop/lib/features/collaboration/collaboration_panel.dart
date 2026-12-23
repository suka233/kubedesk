import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../voice/voice_live.dart';
import 'collaboration_live.dart';
import 'collaboration_takeover.dart';
import 'follow_panel.dart';
import 'participant_avatar.dart';
import 'participant_style.dart';
import 'voice_marks.dart';
import 'voice_panel.dart';

/// The toolbar entry of a session with several people in it: their avatars,
/// piled up, and while somebody else is operating who it is. Opens the
/// roster. It is not there while one person is connected, so the toolbar of a
/// session of one is what it always was.
class CollaborationButton extends StatelessWidget {
  const CollaborationButton({
    super.key,
    required this.live,
    required this.onOpenChanged,
    this.voice,
  });

  final CollaborationLive live;

  /// The voice call of the session, which the roster shows and joins; null
  /// where voice does not exist.
  final VoiceLive? voice;

  /// Told when the roster opens or closes, so the page keeps the toolbar out
  /// while it is open.
  final ValueChanged<bool> onOpenChanged;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) => MenuAnchor(
      onOpen: () => onOpenChanged(true),
      onClose: () => onOpenChanged(false),
      menuChildren: [if (live.multi) CollaborationPanel(live: live, voice: voice)],
      builder: (context, controller, _) {
        if (!live.multi) {
          // The roster goes with the second person.
          if (controller.isOpen) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (controller.isOpen) controller.close();
            });
          }
          return const SizedBox.shrink();
        }
        return _Trigger(
          live: live,
          open: controller.isOpen,
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    ),
  );
}

class _Trigger extends StatelessWidget {
  const _Trigger({required this.live, required this.open, required this.onPressed});

  final CollaborationLive live;
  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final state = live.state;
    final people = state.orderedConnected;
    final operator = state.holder;
    final status = _statusOf(context, live);
    final label = [
      l.collabPanelTitle(people.length),
      if (status != null) status.text,
      l.collabYouFirst,
    ].join('. ');
    return Semantics(
      button: true,
      label: '${l.collabButtonLabel}: $label',
      child: Tooltip(
        message: l.collabButtonTip(people.length),
        child: KdHover(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => InkResponse(
            key: const ValueKey('collab-button'),
            onTap: onPressed,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              height: KdTokens.compactControlHeight,
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: open
                    ? t.accentSoft
                    : hovered
                    ? t.textPrimary.withValues(alpha: 0.07)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParticipantStack(
                    people: people,
                    operatingId: operator == null || operator.id == 0 ? null : operator.id,
                    selfId: state.selfId,
                    size: 22,
                  ),
                  // Quiet while this viewer is the one operating: a lock only
                  // when it is locked.
                  if (state.iHold && state.locked) ...[
                    const SizedBox(width: 2),
                    Icon(Icons.lock_rounded, size: 13, color: t.textTertiary),
                  ],
                  AnimatedSize(
                    duration: KdTokens.medium,
                    curve: KdTokens.curve,
                    alignment: Alignment.centerLeft,
                    child: AnimatedSwitcher(
                      duration: KdTokens.medium,
                      child: status == null
                          ? const SizedBox.shrink(key: ValueKey('collab-status-none'))
                          : _StatusLabel(key: ValueKey(status.key), status: status),
                    ),
                  ),
                  const SizedBox(width: 3),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the small label next to the avatars says.
class _Status {
  const _Status(this.key, this.text, this.person, {this.icon});

  final String key;
  final String text;

  /// Whose colour the dot has; null for the person at the computer.
  final CollaborationParticipant? person;
  final IconData? icon;
}

_Status? _statusOf(BuildContext context, CollaborationLive live) {
  final l = context.l10n;
  final state = live.state;
  if (state.iHold) return null;
  if (state.mode == CollaborationMode.local || state.localOperating) {
    return _Status('local', l.collabStatusLocal, null, icon: Icons.computer_rounded);
  }
  final operator = state.holder;
  if (operator == null) return null;
  final name = participantName(l, operator);
  return state.locked
      ? _Status(
          'locked:${operator.id}',
          l.collabStatusLocked(name),
          operator,
          icon: Icons.lock_rounded,
        )
      : _Status('operating:${operator.id}', l.collabStatusOperating(name), operator);
}

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({super.key, required this.status});

  final _Status status;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final person = status.person;
    final style = person == null ? null : ParticipantStyle.of(context, person);
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 190),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (status.icon != null)
              Icon(status.icon, size: 13, color: style?.fill ?? t.textSecondary)
            else
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: style?.fill),
              ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                status.text,
                key: const ValueKey('collab-status'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium!.copyWith(
                  color: t.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Who is there, who operates, and what this viewer can do about it.
class CollaborationPanel extends StatelessWidget {
  const CollaborationPanel({super.key, required this.live, this.voice});

  final CollaborationLive live;

  /// The voice call of the session; null where voice does not exist.
  final VoiceLive? voice;

  /// Width of the roster.
  static const double width = 328;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final state = live.state;
        final people = state.ordered;
        final connected = state.connectedCount;
        return SizedBox(
          width: width,
          child: Semantics(
            container: true,
            label: l.collabPanelTitle(connected),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: _PanelTitle(count: connected),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 6 * 52.0),
                  child: SingleChildScrollView(
                    // The menu round it scrolls too, and has the primary controller.
                    primary: false,
                    child: Column(
                      children: [
                        for (final person in people)
                          PersonRow(
                            key: ValueKey('collab-row-${person.id}'),
                            live: live,
                            person: person,
                          ),
                      ],
                    ),
                  ),
                ),
                VoicePanelSection(live: live, voice: voice),
                FollowPanelRow(live: live),
                Divider(height: 1, color: t.outline),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: _Footer(live: live),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "Collaboration · 3 people", with the dot drawn instead of typed: a typed dot
/// sits at a different place in the cell of each font, and in Chinese it ends up
/// against the word before it.
class _PanelTitle extends StatelessWidget {
  const _PanelTitle({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = Theme.of(context).textTheme.titleSmall;
    return Semantics(
      header: true,
      label: l.collabPanelTitle(count),
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('collab-title'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.collabPanelTitleName, style: style),
          Container(
            width: 4,
            height: 4,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(shape: BoxShape.circle, color: t.textTertiary),
          ),
          Text(l.collabPanelCount(count), key: const ValueKey('collab-title-count'), style: style),
        ],
      ),
    );
  }
}

/// One person of the roster.
class PersonRow extends StatelessWidget {
  const PersonRow({super.key, required this.live, required this.person});

  final CollaborationLive live;
  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = live.state;
    final role = state.roleOf(person);
    final style = ParticipantStyle.of(context, person);
    final mine = person.id == state.selfId;
    final operating = state.holderId == person.id;
    final name = participantName(l, person);
    // Whoever holds control answers the requests of the others.
    final canAnswer = live.iHold && role == ParticipantRole.requesting;
    final roleText = participantRoleText(l, role);
    final strong = operating || role == ParticipantRole.requesting;
    final label = l.collabAvatarLabel(mine ? '$name, ${l.collabYouTag}' : name, roleText);
    final voiceText = voiceStateText(l, person);
    final use = participantUseText(l, person);
    return Semantics(
      container: true,
      label: [
        if (voiceText == null) label else l.voiceGroupRowLabel(label, voiceText),
        if (use != null) l.collabUsing(use),
      ].join('. '),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Row(
          children: [
            ParticipantAvatar(person: person, size: 30, operating: operating, isSelf: mine),
            const SizedBox(width: 8),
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
                          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (mine) ...[
                        const SizedBox(width: 6),
                        _YouTag(color: style),
                      ],
                    ],
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Icon(_roleIcon(role), size: 13, color: strong ? style.fill : t.textTertiary),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          roleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(
                            color: strong ? t.textPrimary : t.textSecondary,
                            fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (use != null)
                    Text(
                      l.collabUsing(use),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textSecondary),
                    ),
                ],
              ),
            ),
            VoiceStateIcon(person: person),
            if (person.kind != CollaborationParticipantKind.local)
              Tooltip(
                message: collaborationPlatformName(l, person.platform),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    collaborationPlatformIcon(person.platform),
                    size: 16,
                    color: t.textTertiary,
                  ),
                ),
              ),
            if (canAnswer) ...[
              KdIconButton(
                key: ValueKey('collab-decline-${person.id}'),
                icon: Icons.close_rounded,
                tooltip: l.collabDecline,
                size: 30,
                onPressed: () => _answer(context, live, person.id, accept: false),
              ),
              KdIconButton(
                key: ValueKey('collab-allow-${person.id}'),
                icon: Icons.check_rounded,
                tooltip: l.collabAllow,
                tone: KdTone.success,
                size: 30,
                onPressed: () => _answer(context, live, person.id, accept: true),
              ),
            ],
            if (state.canDisconnect(person))
              TextButton(
                key: ValueKey('collab-disconnect-${person.id}'),
                style: TextButton.styleFrom(
                  foregroundColor: t.danger,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: live.busy
                    ? null
                    : () => unawaited(confirmDisconnect(context, live, person)),
                child: Semantics(
                  label: l.collabActionDisconnectFor(name),
                  excludeSemantics: true,
                  child: Text(l.collabActionDisconnect),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

IconData _roleIcon(ParticipantRole role) => switch (role) {
  ParticipantRole.operating => Icons.mouse_rounded,
  ParticipantRole.locked => Icons.lock_rounded,
  ParticipantRole.viewing => Icons.visibility_outlined,
  ParticipantRole.requesting => Icons.back_hand_outlined,
  ParticipantRole.local || ParticipantRole.localOperating => Icons.computer_rounded,
  ParticipantRole.agent || ParticipantRole.agentOperating => Icons.smart_toy_outlined,
};

Future<void> _answer(
  BuildContext context,
  CollaborationLive live,
  int id, {
  required bool accept,
}) async {
  final ok = await live.answer(id, accept: accept);
  if (!ok && context.mounted) showKdToast(context, context.l10n.collabActionFailed);
}

/// "You", next to this viewer's name.
class _YouTag extends StatelessWidget {
  const _YouTag({required this.color});

  final ParticipantStyle color;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.wash(t.surfaceRaised, 0.18),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        context.l10n.collabYouTag,
        key: const ValueKey('collab-you-tag'),
        style: Theme.of(context).textTheme.labelSmall!.copyWith(
          color: t.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// What this viewer can do, by how control stands.
class _Footer extends StatelessWidget {
  const _Footer({required this.live});

  final CollaborationLive live;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final state = live.state;
    final self = state.self;
    final operator = state.holder;
    final busy = live.busy;
    final hint = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary);

    Future<void> run(Future<bool> Function() action) async {
      final ok = await action();
      if (!ok && context.mounted) showKdToast(context, l.collabActionFailed);
    }

    // The first button has the keyboard when the roster opens.
    Widget filled(String key, String label, VoidCallback? onPressed, {bool first = false}) =>
        FilledButton(
          key: ValueKey(key),
          autofocus: first,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          onPressed: busy ? null : onPressed,
          child: Text(label),
        );
    Widget outlined(String key, String label, VoidCallback? onPressed, {bool first = false}) =>
        OutlinedButton(
          key: ValueKey(key),
          autofocus: first,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          onPressed: busy ? null : onPressed,
          child: Text(label),
        );
    Widget block(String text, {List<Widget> actions = const []}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, key: const ValueKey('collab-hint'), style: hint),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: actions),
        ],
      ],
    );

    if (self == null || !self.canInput) return block(l.collabHintNoInput);
    if (state.iHold) {
      return block(
        state.locked ? l.collabHintMineLocked : l.collabHintMineAuto,
        actions: [
          if (state.locked)
            filled(
              'collab-unlock',
              l.collabUnlockMine,
              () => run(() => live.setLocked(false)),
              first: true,
            )
          else
            outlined(
              'collab-lock',
              l.collabLockMine,
              () => run(() => live.setLocked(true)),
              first: true,
            ),
          outlined('collab-give-back', l.collabGiveBack, () => run(live.giveBack)),
        ],
      );
    }
    if (state.mode == CollaborationMode.local || state.localOperating) {
      return block(l.collabHintLocal);
    }
    if (operator == null) {
      return block(
        l.collabHintIdle,
        actions: [
          filled('collab-take', l.collabTakeControl, () => run(live.requestControl), first: true),
        ],
      );
    }
    final name = participantName(l, operator);
    if (state.locked) {
      final takeOver = [
        if (state.canDisconnect(operator))
          outlined(
            'collab-take-over',
            l.collabActionTakeOver,
            () => unawaited(confirmDisconnect(context, live, operator, takeOver: true)),
          ),
      ];
      if (live.waiting) {
        return block(
          l.collabWaiting(name),
          actions: [
            outlined(
              'collab-cancel-request',
              l.collabCancelRequest,
              () => run(live.cancelRequest),
              first: true,
            ),
            ...takeOver,
          ],
        );
      }
      return block(
        l.collabHintLocked(name),
        actions: [
          filled('collab-request', l.collabRequest, () => run(live.requestControl), first: true),
          ...takeOver,
        ],
      );
    }
    return block(l.collabHintOperatorAuto);
  }
}
