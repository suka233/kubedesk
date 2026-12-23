import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_notice.dart';
import 'collaboration_live.dart';
import 'participant_avatar.dart';
import 'participant_style.dart';

/// What a short notice says.
String collabToastText(AppLocalizations l, CollabToast toast) {
  final names = [for (final p in toast.people) participantName(l, p)];
  final first = names.first;
  switch (toast.kind) {
    case CollabToastKind.joined:
      return switch (names.length) {
        1 => l.collabJoinedOne(first),
        2 => l.collabJoinedTwo(first, names[1]),
        _ => l.collabJoinedMany(first, names[1], names.length - 2),
      };
    case CollabToastKind.left:
      return switch (names.length) {
        1 => l.collabLeftOne(first),
        2 => l.collabLeftTwo(first, names[1]),
        _ => l.collabLeftMany(first, names[1], names.length - 2),
      };
    case CollabToastKind.rejected:
      return l.collabRequestRejected(first);
    case CollabToastKind.inkCleared:
      return l.inkClearedAll(first);
    case CollabToastKind.followSwitched:
      return l.followSwitched(first, toast.number ?? 1);
    case CollabToastKind.sharedAction:
      return switch (toast.action) {
        CollaborationSharedAction.matchWindow => l.collabActionMatchWindow(first),
        CollaborationSharedAction.virtualDisplay => l.collabActionVirtualDisplay(first),
        CollaborationSharedAction.switchDirection => l.collabActionSwitchDirection(first),
        CollaborationSharedAction.lockScreen => l.collabActionLockScreen(first),
        CollaborationSharedAction.logout => l.collabActionLogout(first),
        CollaborationSharedAction.restart => l.collabActionRestart(first),
        _ => l.collabActionVirtualDisplay(first),
      };
  }
}

/// The short notices over the picture: somebody came or went, somebody did
/// something to the whole computer, a request was turned down. Each stays three
/// seconds and fades in and out, one under the other.
class CollaborationToasts extends StatelessWidget {
  const CollaborationToasts({super.key, required this.live});

  final CollaborationLive live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      final toasts = live.toasts;
      if (toasts.isEmpty) return const SizedBox.shrink();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final toast in toasts)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _ToastPill(key: ValueKey('collab-toast-${toast.serial}'), toast: toast),
            ),
        ],
      );
    },
  );
}

class _ToastPill extends StatefulWidget {
  const _ToastPill({super.key, required this.toast});

  final CollabToast toast;

  @override
  State<_ToastPill> createState() => _ToastPillState();
}

class _ToastPillState extends State<_ToastPill> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: CollaborationLive.toastTime,
  )..forward();

  // In over the first 8 %, out over the last 12 %.
  late final Animation<double> _opacity = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 8),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 80),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 12),
  ]).animate(_c);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final toast = widget.toast;
    final text = collabToastText(l, toast);
    final rejected = toast.kind == CollabToastKind.rejected;
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position:
            Tween<Offset>(
              begin: const Offset(0, -0.4),
              end: Offset.zero,
            ).animate(
              CurvedAnimation(
                parent: _c,
                curve: const Interval(0, 0.08, curve: Curves.easeOut),
              ),
            ),
        child: Semantics(
          liveRegion: true,
          label: text,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 420),
            padding: const EdgeInsets.fromLTRB(6, 5, 16, 5),
            decoration: BoxDecoration(
              color: t.surfaceRaised.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: rejected ? t.warning.withValues(alpha: 0.6) : t.outline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ParticipantStack(people: toast.people, size: 18, limit: 3),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The cards of people who ask this viewer for control: who, and Allow or
/// Decline. A card goes by itself after thirty seconds, and a thin line at its
/// foot shows how long is left.
class ControlRequestCards extends StatelessWidget {
  const ControlRequestCards({super.key, required this.live});

  final CollaborationLive live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      final cards = live.requestCards.take(3).toList();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < cards.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
              // Slides in from under the toolbar as it comes.
              child: TweenAnimationBuilder<double>(
                key: ValueKey('collab-request-entry-${cards[i].id}'),
                tween: Tween(begin: 0, end: 1),
                duration: KdTokens.medium,
                curve: KdTokens.curve,
                builder: (context, value, child) => Opacity(
                  opacity: value,
                  child: Transform.translate(offset: Offset(0, (1 - value) * -10), child: child),
                ),
                child: _RequestCard(
                  key: ValueKey('collab-request-${cards[i].id}'),
                  live: live,
                  person: cards[i],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({super.key, required this.live, required this.person});

  final CollaborationLive live;
  final CollaborationParticipant person;

  Future<void> _answer(BuildContext context, {required bool accept}) async {
    final ok = await live.answer(person.id, accept: accept);
    if (!ok && context.mounted) showKdToast(context, context.l10n.collabActionFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = ParticipantStyle.of(context, person);
    final title = l.collabRequestCard(participantName(l, person));
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$title. ${l.collabRequestCardHint}',
      child: SessionNoticeCard(
        tone: KdTone.accent,
        maxWidth: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ParticipantAvatar(person: person, size: 28),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(
                        l.collabRequestCardHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                TextButton(
                  key: ValueKey('collab-request-decline-${person.id}'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: () => _answer(context, accept: false),
                  child: Text(l.collabDecline),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  key: ValueKey('collab-request-allow-${person.id}'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: () => _answer(context, accept: true),
                  child: Text(l.collabAllow),
                ),
                const SizedBox(width: 6),
              ],
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 1, end: 0),
                duration: CollaborationLive.requestTime,
                builder: (context, value, _) => ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    key: const ValueKey('collab-request-countdown'),
                    value: value,
                    minHeight: 2,
                    color: style.fill,
                    backgroundColor: t.outline,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Why the click that was just made did nothing: whose control it is. When
/// that control is locked it offers to ask for it.
class ControlBlockedHint extends StatelessWidget {
  const ControlBlockedHint({
    super.key,
    required this.hint,
    required this.onRequest,
    this.onTakeOver,
  });

  final BlockedHint hint;

  /// Asks the operator for control; offered only for a locked one.
  final VoidCallback onRequest;

  /// Takes over from the operator who locked control; null where this viewer may not.
  final VoidCallback? onTakeOver;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final name = participantName(l, hint.operator);
    final local = hint.operator.kind == CollaborationParticipantKind.local;
    final text = hint.locked
        ? l.collabBlockedLocked(name)
        : local
        ? l.collabBlockedLocal
        : l.collabBlockedOperating(name);
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        margin: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outlineStrong),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ParticipantAvatar(person: hint.operator, size: 22, operating: true),
            const SizedBox(width: 6),
            if (hint.locked) ...[
              Icon(Icons.lock_rounded, size: 15, color: t.textSecondary),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                text,
                key: const ValueKey('collab-blocked-text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            if (hint.locked) ...[
              const SizedBox(width: 12),
              if (hint.requested)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    l.collabBlockedWaiting,
                    style: Theme.of(
                      context,
                    ).textTheme.labelMedium!.copyWith(color: t.textSecondary),
                  ),
                )
              else
                FilledButton(
                  key: const ValueKey('collab-blocked-request'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: onRequest,
                  child: Text(l.collabRequest),
                ),
              if (onTakeOver != null) ...[
                const SizedBox(width: 6),
                OutlinedButton(
                  key: const ValueKey('collab-blocked-take-over'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: onTakeOver,
                  child: Text(l.collabActionTakeOver),
                ),
              ],
            ] else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}

/// Says that the picture no longer follows the operator, because the viewer
/// moved it, and offers to follow again. It stays until they do, or until
/// following again would show them nothing new.
class FollowPausedPill extends StatelessWidget {
  const FollowPausedPill({super.key, required this.operator, required this.onResume});

  /// Whom the picture followed.
  final CollaborationParticipant operator;

  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = ParticipantStyle.of(context, operator);
    final text = l.followPausedPill(participantName(l, operator));
    return Semantics(
      container: true,
      label: text,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
        padding: const EdgeInsetsDirectional.fromSTEB(12, 5, 5, 5),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outlineStrong),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Icon(Icons.pause_circle_outline_rounded, size: 18, color: style.fill),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: ExcludeSemantics(
                child: Text(
                  text,
                  key: const ValueKey('follow-pill-text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            const SizedBox(width: 10),
            TextButton(
              key: const ValueKey('follow-pill-resume'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, KdTokens.compactControlHeight),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                foregroundColor: t.accent,
                backgroundColor: t.accentSoft,
                shape: const StadiumBorder(),
              ),
              onPressed: onResume,
              child: Text(l.followResume),
            ),
          ],
        ),
      ),
    );
  }
}
