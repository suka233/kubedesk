import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// A bordered line with a title, a sentence under it and a switch; the whole line is the
/// switch's hit area.
class KvmSwitchTile extends StatelessWidget {
  const KvmSwitchTile({
    super.key,
    required this.switchKey,
    required this.title,
    required this.body,
    required this.value,
    required this.onChanged,
    this.footer,
    this.highlight = true,
  });

  final Key switchKey;
  final String title;
  final String body;
  final bool value;
  final ValueChanged<bool>? onChanged;

  /// Under the sentence, inside the line.
  final Widget? footer;

  /// The line is tinted while the switch is on.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final on = value && highlight;
    return MergeSemantics(
      child: Material(
        color: on ? t.accentSoft : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          side: BorderSide(color: on ? t.accent.withValues(alpha: 0.45) : t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged!(!value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(body, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                      if (footer != null) ...[const SizedBox(height: KdTokens.s8), footer!],
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s16),
                Switch(key: switchKey, value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small heading of a part of the card.
class KvmSectionTitle extends StatelessWidget {
  const KvmSectionTitle(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: KdTokens.s8),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title.toUpperCase(),
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: context.kd.textTertiary,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// A short state in a small rounded label.
class KvmTag extends StatelessWidget {
  const KvmTag({super.key, required this.label, required this.tone, this.dot = false});

  final String label;
  final KdTone tone;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = tone == KdTone.neutral ? t.textSecondary : tone.foreground(t);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: tone.background(t), borderRadius: BorderRadius.circular(99)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[KdStatusDot(tone: tone, size: 6), const SizedBox(width: 5)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A shortcut such as `Ctrl+Alt+Shift+Esc` drawn on key caps.
class KvmHotkeyCaps extends StatelessWidget {
  const KvmHotkeyCaps(this.parts, {super.key});

  final List<String> parts;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 4,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (var i = 0; i < parts.length; i++) ...[
        if (i > 0) Text('+', style: TextStyle(color: context.kd.textTertiary, fontSize: 12)),
        KdKeyCap(parts[i]),
      ],
    ],
  );
}
