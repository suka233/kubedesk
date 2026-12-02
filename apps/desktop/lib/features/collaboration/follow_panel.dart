import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collaboration_live.dart';
import 'follow_live.dart';
import 'participant_style.dart';

/// The row of the roster that switches following the operator on and off, and
/// says what following is doing. When it is paused, the same row has the way to
/// resume.
class FollowPanelRow extends StatelessWidget {
  const FollowPanelRow({super.key, required this.live});

  final CollaborationLive live;

  /// What the row says about [mode].
  static String statusText(BuildContext context, FollowLive follow) {
    final l = context.l10n;
    return switch (follow.mode) {
      FollowMode.off => l.followStatusOff,
      FollowMode.following => l.followStatusFollowing(
        follow.operator == null ? '' : participantName(l, follow.operator!),
      ),
      FollowMode.followingLocal => l.followStatusLocal,
      FollowMode.idle => l.followStatusIdle,
      FollowMode.mine => l.followStatusMine,
      FollowMode.paused => l.followStatusPaused,
    };
  }

  Future<void> _toggle(BuildContext context, bool on) async {
    final ok = await live.follow.setEnabled(on);
    if (!ok && context.mounted) showKdToast(context, context.l10n.collabActionFailed);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([live, live.follow]),
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      final follow = live.follow;
      final on = live.state.followOperator;
      final mode = follow.mode;
      final status = statusText(context, follow);
      final following = mode == FollowMode.following || mode == FollowMode.followingLocal;
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
        child: Tooltip(
          message: status,
          waitDuration: const Duration(milliseconds: 600),
          child: InkWell(
            key: const ValueKey('follow-row'),
            borderRadius: BorderRadius.circular(KdTokens.rSmall),
            // The switch is the stop for the keyboard; the row is for the pointer.
            canRequestFocus: false,
            onTap: () => _toggle(context, !on),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: AnimatedContainer(
                      duration: KdTokens.fast,
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: following ? t.accentSoft : t.surfaceSunken,
                      ),
                      child: Icon(
                        Icons.near_me_rounded,
                        size: 16,
                        color: following ? t.accent : t.textTertiary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // The way to resume is on the line of the title, so that the
                        // sentence under it has the width of the whole row.
                        Row(
                          children: [
                            Expanded(
                              child: ExcludeSemantics(
                                child: Text(
                                  l.followTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                            if (mode == FollowMode.paused) ...[
                              const SizedBox(width: 6),
                              Semantics(
                                button: true,
                                label: l.followResume,
                                excludeSemantics: true,
                                child: TextButton(
                                  key: const ValueKey('follow-row-resume'),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(0, 26),
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    foregroundColor: t.accent,
                                    backgroundColor: t.accentSoft,
                                    shape: const StadiumBorder(),
                                    visualDensity: VisualDensity.compact,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: follow.resume,
                                  child: Text(l.followResumeShort, style: text.labelMedium),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        ExcludeSemantics(
                          child: Text(
                            status,
                            key: const ValueKey('follow-status'),
                            // Two lines: a sentence of one line is cut to a few words.
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall!.copyWith(color: t.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 2),
                  Semantics(
                    label: l.followTitle,
                    value: status,
                    child: Transform.scale(
                      scale: 0.8,
                      child: Switch(
                        key: const ValueKey('follow-switch'),
                        value: on,
                        onChanged: (value) => _toggle(context, value),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
