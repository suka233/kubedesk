import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collab_labels.dart';
import 'session_follow.dart';

/// What the row says under its title.
String followStatusText(AppLocalizations l, SessionFollow follow) {
  final who = follow.leader;
  return switch (follow.status) {
    FollowStatus.off => l.followOff,
    FollowStatus.mine => l.followMine,
    FollowStatus.nobody => l.followNobody,
    FollowStatus.local => l.followFollowingLocal,
    FollowStatus.other => l.followFollowing(who == null ? '' : participantName(l, who)),
    FollowStatus.paused => l.followPaused,
  };
}

/// The row of the list of people that switches following the operator on and off, says what
/// it does just now, and, while it is paused, has the button to resume.
class FollowPanelRow extends StatelessWidget {
  const FollowPanelRow({super.key, required this.follow});

  final SessionFollow follow;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([follow, follow.collab]),
    builder: (context, _) {
      final t = context.kd;
      final l = context.l10n;
      final text = Theme.of(context).textTheme;
      final on = follow.preference;
      final status = followStatusText(l, follow);
      final paused = follow.status == FollowStatus.paused;
      void toggle() => follow.setPreference(!on);
      return KdListGroup(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    container: true,
                    toggled: on,
                    label: l.followTitle,
                    value: status,
                    onTap: toggle,
                    excludeSemantics: true,
                    child: InkWell(
                      key: const ValueKey('follow-row'),
                      onTap: toggle,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 56),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            KdTokens.s16,
                            KdTokens.s8,
                            KdTokens.s8,
                            KdTokens.s8,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.my_location_rounded,
                                size: 20,
                                color: on ? t.accent : t.textTertiary,
                              ),
                              const SizedBox(width: KdTokens.s12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      l.followTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.bodyLarge!.copyWith(
                                        fontWeight: FontWeight.w500,
                                        color: t.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      status,
                                      key: const ValueKey('follow-status'),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.bodySmall!.copyWith(color: t.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (paused)
                  TextButton(
                    key: const ValueKey('follow-resume'),
                    onPressed: follow.resume,
                    style: TextButton.styleFrom(
                      foregroundColor: t.accent,
                      minimumSize: const Size(56, 44),
                      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                    ),
                    child: Text(l.followResume),
                  ),
                ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.only(right: KdTokens.s12),
                    child: Switch(
                      key: const ValueKey('follow-switch'),
                      value: on,
                      onChanged: (_) => toggle(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// The capsule over the toolbar while following is paused and resuming would change what the
/// person sees: "Paused following Mira", and the button to resume. It goes when they resume or
/// when there is nothing more to resume to.
class FollowPausedPill extends StatelessWidget {
  const FollowPausedPill({super.key, required this.follow});

  final SessionFollow follow;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([follow, follow.collab]),
    builder: (context, _) {
      final instant = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      final who = follow.leader;
      final show = follow.needsResume && who != null;
      return AnimatedSwitcher(
        duration: instant ? Duration.zero : KdTokens.medium,
        switchInCurve: KdTokens.curve,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(begin: const Offset(0, 0.25), end: Offset.zero).animate(animation),
            child: child,
          ),
        ),
        child: show
            ? _Pill(
                key: const ValueKey('follow-paused-pill'),
                name: participantName(context.l10n, who),
                onResume: follow.resume,
              )
            : const SizedBox.shrink(key: ValueKey('follow-paused-none')),
      );
    },
  );
}

class _Pill extends StatelessWidget {
  const _Pill({super.key, required this.name, required this.onResume});

  final String name;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final label = l.followPausedPill(name);
    return Semantics(
      container: true,
      liveRegion: true,
      label: label,
      child: Material(
        color: t.surfaceRaised.withValues(alpha: 0.97),
        elevation: 6,
        shadowColor: Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
          side: BorderSide(color: t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s4, KdTokens.s4),
            // The words and the button each get the room they need: when both do not fit on
            // one line, the button goes below the words, on the right.
            child: LayoutBuilder(
              builder: (context, box) => Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.pause_circle_outline_rounded, size: 20, color: t.textSecondary),
                        const SizedBox(width: KdTokens.s8),
                        Flexible(
                          child: ExcludeSemantics(
                            child: Text(
                              label,
                              style: text.labelLarge!.copyWith(color: t.textPrimary, height: 1.25),
                            ),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s4),
                      ],
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('follow-resume-pill'),
                    onPressed: onResume,
                    style: TextButton.styleFrom(
                      foregroundColor: t.accent,
                      minimumSize: const Size(64, 44),
                      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                    ),
                    // The full words when they fit beside the margins of the capsule, and the
                    // short ones when they do not: either says what the button does.
                    child: Builder(
                      builder: (context) {
                        final painter = TextPainter(
                          text: TextSpan(
                            text: l.followResumeAction,
                            style: DefaultTextStyle.of(context).style.merge(text.labelLarge),
                          ),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                        )..layout();
                        final fits = painter.width + 2 * KdTokens.s12 <= box.maxWidth;
                        return Semantics(
                          label: l.followResumeAction,
                          excludeSemantics: true,
                          child: Text(
                            fits ? l.followResumeAction : l.followResume,
                            textAlign: TextAlign.center,
                          ),
                        );
                      },
                    ),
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

/// A dark film over the picture that thins out in 200 ms each time the picture goes to
/// another display, so that the change reads as a fade and not as a cut. Nothing with fewer
/// animations asked for.
class FollowVeil extends StatelessWidget {
  const FollowVeil({super.key, required this.follow});

  final SessionFollow follow;

  /// How long the new picture takes to come up.
  static const Duration fade = Duration(milliseconds: 200);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: follow.switched,
    builder: (context, count, _) {
      if (count == 0 || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
        return const SizedBox.shrink();
      }
      return IgnorePointer(
        child: TweenAnimationBuilder<double>(
          key: ValueKey('follow-veil-$count'),
          tween: Tween(begin: 0.85, end: 0),
          duration: fade,
          curve: Curves.easeOut,
          builder: (context, opacity, _) => opacity <= 0
              ? const SizedBox.shrink()
              : ColoredBox(
                  color: context.kd.videoBackdrop.withValues(alpha: opacity),
                  child: const SizedBox.expand(),
                ),
        ),
      );
    },
  );
}
