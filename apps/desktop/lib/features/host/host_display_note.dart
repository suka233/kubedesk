import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// What the host panel says about a controller's virtual screen: a warning box
/// with a title, a line of explanation and a button to end it, or with [slim]
/// one line for the bar. Used for the virtual display a controller added and
/// for the screen that matches its window.
class HostDisplayNote extends StatelessWidget {
  const HostDisplayNote({
    super.key,
    required this.noteKey,
    required this.title,
    required this.body,
    required this.slimLine,
    this.icon = Icons.add_to_queue_rounded,
    this.endKey,
    this.endLabel,
    this.onEnd,
    this.height,
    this.slim = false,
  });

  /// Key of the box (or of the line, on the bar).
  final Key noteKey;
  final String title;
  final String body;

  /// The one line that stands for the note on the bar.
  final String slimLine;
  final IconData icon;

  /// The button that ends it; none where the client cannot.
  final Key? endKey;
  final String? endLabel;
  final VoidCallback? onEnd;

  /// A fixed height, where the window around it is sized by it.
  final double? height;
  final bool slim;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final end = endLabel == null
        ? null
        : FilledButton(
            key: endKey,
            style: FilledButton.styleFrom(
              backgroundColor: t.danger,
              foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
              minimumSize: Size(0, slim ? 26 : 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              textStyle: text.labelMedium!.copyWith(fontWeight: FontWeight.w700),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onEnd,
            child: Text(endLabel!),
          );
    if (slim) {
      return Semantics(
        container: true,
        liveRegion: true,
        label: slimLine,
        child: Row(
          key: noteKey,
          children: [
            const KdStatusDot(tone: KdTone.warning, pulse: true, size: 8),
            const SizedBox(width: 6),
            Icon(icon, size: 15, color: t.warning),
            const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: body,
                child: Text(
                  slimLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelMedium!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (end != null) ...[const SizedBox(width: 6), end],
          ],
        ),
      );
    }
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$title. $body',
      child: Container(
        key: noteKey,
        height: height,
        padding: const EdgeInsets.fromLTRB(KdTokens.s12, 8, KdTokens.s8, 8),
        decoration: BoxDecoration(
          color: t.warningSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.warning.withValues(alpha: 0.55)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const KdStatusDot(tone: KdTone.warning, pulse: true, size: 9),
                const SizedBox(width: KdTokens.s8),
                Icon(icon, size: 18, color: t.warning),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                ),
                ?end,
              ],
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 26, right: KdTokens.s4),
              child: Text(
                body,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
