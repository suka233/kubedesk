import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart' show CollaborationMode;
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collab_avatar.dart';
import 'collab_labels.dart';
import 'collab_palette.dart';
import 'session_collab.dart';

/// The bar at the top of the picture while several people are on the computer:
/// who is there, and, when it is not this phone, who operates. A tap opens the
/// list. Nothing of it shows while this phone is the only controller.
class CollabPill extends StatelessWidget {
  const CollabPill({super.key, required this.collab, required this.onOpen});

  final SessionCollab collab;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: collab,
    builder: (context, _) {
      if (!collab.multi) return const SizedBox.shrink();
      return _Pill(collab: collab, onOpen: onOpen);
    },
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.collab, required this.onOpen});

  final SessionCollab collab;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final roster = collab.roster;
    final status = statusText(l, collab);
    final holder = collab.holder;
    final instant = MediaQuery.disableAnimationsOf(context);
    final label = [
      l.collabStackLabel(roster.length),
      ?status,
      if (collab.voiceActive) l.voiceGroupPanelActive(collab.voiceCount),
    ].join('. ');
    final Widget? lead = switch (collab.control) {
      CollabControl.theirs when holder != null => Container(
        key: const ValueKey('collab-status-dot'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: ParticipantLook.of(holder, t.brightness).fill,
          border: Border.all(color: t.surfaceRaised, width: 1),
        ),
      ),
      CollabControl.theirsLocked => Icon(
        Icons.lock_rounded,
        key: const ValueKey('collab-status-lock'),
        size: 15,
        color: t.textSecondary,
      ),
      CollabControl.local => Icon(
        Icons.desktop_windows_rounded,
        key: const ValueKey('collab-status-local'),
        size: 15,
        color: t.textSecondary,
      ),
      _ => null,
    };
    final statusSwitcher = AnimatedSwitcher(
      duration: instant ? Duration.zero : KdTokens.medium,
      child: status == null
          ? const SizedBox(key: ValueKey('collab-no-status'), width: KdTokens.s4)
          : Padding(
              key: ValueKey(status),
              padding: const EdgeInsets.only(left: KdTokens.s8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?lead,
                  if (lead != null) const SizedBox(width: 7),
                  Flexible(
                    // Who operates is what the bar says: with large text it takes the lines
                    // it needs rather than being cut.
                    child: Text(
                      status,
                      style: text.labelLarge!.copyWith(color: t.textPrimary, height: 1.2),
                    ),
                  ),
                ],
              ),
            ),
    );
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onOpen,
      child: Material(
        key: const ValueKey('collab-pill'),
        color: t.surfaceRaised.withValues(alpha: 0.96),
        elevation: 6,
        shadowColor: Colors.black54,
        shape: StadiumBorder(side: BorderSide(color: t.outline)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kdMinTouchTarget + 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s8,
                KdTokens.s4,
                KdTokens.s12,
                KdTokens.s4,
              ),
              // The avatars and the words about who operates share a line; with large text
              // on a narrow screen the words go below the avatars, whole.
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: KdTokens.s4,
                children: [
                  AvatarStack(
                    people: roster,
                    holderId: collab.control == CollabControl.idle ? null : collab.state.holderId,
                    locked: collab.state.mode == CollaborationMode.locked,
                    showVoice: true,
                  ),
                  // With fewer animations the size changes at once: an animation of no
                  // length would only start itself from inside the layout.
                  instant
                      ? statusSwitcher
                      : AnimatedSize(
                          duration: KdTokens.medium,
                          curve: KdTokens.curve,
                          alignment: Alignment.centerLeft,
                          child: statusSwitcher,
                        ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
