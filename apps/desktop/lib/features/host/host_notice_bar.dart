import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// One slim notice under the top of a window, with an icon, a sentence, an
/// optional [action] and a close button. [quiet] is a notice that needs only a
/// glance.
class HostNoticeBar extends StatelessWidget {
  const HostNoticeBar({
    super.key,
    required this.message,
    required this.icon,
    required this.iconColor,
    required this.onDismiss,
    this.quiet = false,
    this.action,
  });

  final String message;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onDismiss;
  final bool quiet;

  /// A button, or a small progress indicator, after the sentence.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      container: true,
      liveRegion: true,
      label: message,
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.only(left: KdTokens.s16, right: KdTokens.s4, top: 4, bottom: 4),
        decoration: BoxDecoration(
          color: quiet ? t.surfaceSunken : t.accentSoft,
          border: Border(bottom: BorderSide(color: t.outline)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: iconColor),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            if (action case final button?) ...[button, const SizedBox(width: KdTokens.s4)],
            KdIconButton(
              icon: Icons.close_rounded,
              tooltip: context.l10n.hostEndDismiss,
              size: 32,
              iconSize: 18,
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// Eases a notice in and out; [child] is null while there is none.
class HostNoticeSlot extends StatelessWidget {
  const HostNoticeSlot({super.key, required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: KdTokens.medium,
    curve: KdTokens.curve,
    alignment: Alignment.topCenter,
    child: child ?? const SizedBox(width: double.infinity),
  );
}
