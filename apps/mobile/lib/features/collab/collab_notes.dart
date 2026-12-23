import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collab_avatar.dart';
import 'collab_labels.dart';
import 'collab_takeover.dart';
import 'session_collab.dart';

/// The short notes under the bar at the top of the picture: who came and went, a
/// click that was held back, a request for control that waits for an answer. They
/// take taps (a request is answered here), so unlike the status badges they sit
/// outside the part of the page that ignores touches.
class CollabNotes extends StatelessWidget {
  const CollabNotes({super.key, required this.collab});

  final SessionCollab collab;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: collab,
    builder: (context, _) {
      if (!collab.multi && collab.toasts.isEmpty) return const SizedBox.shrink();
      final instant = MediaQuery.disableAnimationsOf(context);
      final column = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (collab.use.open)
            _Entrance(
              key: const ValueKey('in-use'),
              child: _Slot(child: ComputerInUseCard(collab: collab)),
            ),
          for (final person in collab.requests)
            _Entrance(
              key: ValueKey('request-${person.id}'),
              child: _Slot(
                child: RequestCard(collab: collab, person: person),
              ),
            ),
          for (final toast in collab.toasts)
            _Entrance(
              key: ValueKey('toast-${toast.id}'),
              child: _Slot(
                child: CollabToastCard(collab: collab, toast: toast),
              ),
            ),
        ],
      );
      // With fewer animations the size changes at once: an animation of no length would
      // only start itself from inside the layout.
      if (instant) return column;
      return AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: column,
      );
    },
  );
}

class _Slot extends StatelessWidget {
  const _Slot({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: KdTokens.s8),
    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: child),
  );
}

/// Fades and slides a note in.
class _Entrance extends StatelessWidget {
  const _Entrance({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: KdTokens.medium,
      curve: KdTokens.curve,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, (1 - v) * -10), child: child),
      ),
      child: child,
    );
  }
}

/// A one-line note: the people it is about, what happened, and sometimes a button.
class CollabToastCard extends StatelessWidget {
  const CollabToastCard({super.key, required this.collab, required this.toast});

  final SessionCollab collab;
  final CollabToast toast;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = toastText(l, toast);
    final waiting = toast.kind == CollabToastKind.blocked && toast.locked && collab.iAmRequesting;
    final canAsk =
        toast.kind == CollabToastKind.blocked &&
        toast.locked &&
        !collab.iAmRequesting &&
        collab.canInput &&
        !collab.iAmHolder;
    final holder = toast.person;
    final canTakeOver =
        toast.kind == CollabToastKind.blocked &&
        toast.locked &&
        holder != null &&
        collab.state.canDisconnect(holder);
    final name = holder == null ? '' : participantName(l, holder);
    final people = toast.people.take(3).toList();
    final shown = waiting ? l.collabActionWaiting(name) : text;
    Widget button(String key, String label, VoidCallback onPressed) => TextButton(
      key: ValueKey('collab-toast-$key'),
      onPressed: collab.busy ? null : onPressed,
      style: TextButton.styleFrom(
        foregroundColor: t.accent,
        minimumSize: const Size(48, 44),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
      ),
      child: Text(label),
    );
    final ask = canAsk
        ? button('request', l.collabActionRequest, () => unawaited(collab.requestControl()))
        : waiting
        ? button('cancel', l.collabActionCancelRequest, () => unawaited(collab.cancelRequest()))
        : null;
    final takeOver = canTakeOver
        ? button(
            'take-over',
            l.collabActionTakeOver,
            () => unawaited(confirmDisconnect(context, collab, holder, takeOver: true)),
          )
        : null;
    final note = [
      if (people.isEmpty || toast.kind == CollabToastKind.failed)
        Icon(toastIcon(toast), size: 20, color: t.warning)
      else
        AvatarStack(people: people, size: 22, limit: 3),
      const SizedBox(width: KdTokens.s8),
      Flexible(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
          // The note says its words once: the live region above carries them.
          child: ExcludeSemantics(
            child: Text(
              shown,
              style: Theme.of(context).textTheme.labelLarge!.copyWith(
                color: t.textPrimary,
                height: 1.3,
              ),
            ),
          ),
        ),
      ),
    ];
    return Semantics(
      liveRegion: true,
      label: shown,
      child: Material(
        key: ValueKey('collab-toast-${toast.kind.name}'),
        color: t.surfaceRaised.withValues(alpha: 0.96),
        elevation: 4,
        shadowColor: Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              KdTokens.s12,
              KdTokens.s4,
              ask != null || canTakeOver ? KdTokens.s4 : KdTokens.s16,
              KdTokens.s4,
            ),
            child: takeOver == null
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ...note,
                      if (ask != null) ...[const SizedBox(width: KdTokens.s4), ask],
                    ],
                  )
                // Two buttons do not fit next to the words.
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: KdTokens.s8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: note),
                      ),
                      Wrap(alignment: WrapAlignment.center, children: [?ask, takeOver]),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// "Somebody wants control": answered here while this phone holds it.
class RequestCard extends StatelessWidget {
  const RequestCard({super.key, required this.collab, required this.person});

  final SessionCollab collab;
  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final name = participantName(l, person);
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.collabRequestTitle(name),
      child: Material(
        key: ValueKey('collab-request-card-${person.id}'),
        color: t.surfaceRaised,
        elevation: 8,
        shadowColor: Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard + 4),
          side: BorderSide(color: t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(KdTokens.s12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ParticipantAvatar(participant: person, size: 32),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l.collabRequestTitle(name),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall!.copyWith(
                            color: t.textPrimary,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          collabPlatformName(l, person.platform),
                          style: Theme.of(context).textTheme.bodySmall!.copyWith(
                            color: t.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: KdTokens.s12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('collab-card-decline'),
                      onPressed: collab.busy
                          ? null
                          : () => unawaited(collab.answer(person.id, accept: false)),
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
                      key: const ValueKey('collab-card-allow'),
                      onPressed: collab.busy
                          ? null
                          : () => unawaited(collab.answer(person.id, accept: true)),
                      child: Semantics(
                        label: l.collabActionAllowFor(name),
                        excludeSemantics: true,
                        child: Text(l.collabActionAllow),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
