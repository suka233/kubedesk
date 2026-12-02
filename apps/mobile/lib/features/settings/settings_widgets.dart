import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// One option of a [SettingsChoice].
class SettingsChoiceOption<T> {
  const SettingsChoiceOption(this.value, this.label, {this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

/// Segmented control with touch-sized (44) segments.
class SettingsChoice<T> extends StatelessWidget {
  const SettingsChoice({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    required this.semanticLabel,
  });

  final T value;
  final List<SettingsChoiceOption<T>> options;
  final ValueChanged<T> onChanged;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      container: true,
      label: semanticLabel,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.outline),
        ),
        child: Row(
          children: [
            for (final o in options)
              Expanded(
                child: _Segment(
                  option: o,
                  selected: o.value == value,
                  onTap: () => onChanged(o.value),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Segment<T> extends StatelessWidget {
  const _Segment({required this.option, required this.selected, required this.onTap});

  final SettingsChoiceOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final radius = BorderRadius.circular(KdTokens.rControl - 3);
    return Semantics(
      button: true,
      selected: selected,
      label: option.label,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: AnimatedContainer(
            duration: KdTokens.fast,
            curve: KdTokens.curve,
            constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              // Dark: the raised tile is hard to tell from the track, so the
              // selection is tinted with the accent.
              color: selected ? (t.isDark ? t.accentSoft : t.surface) : Colors.transparent,
              borderRadius: radius,
              border: Border.all(
                color: selected
                    ? (t.isDark ? t.accent.withValues(alpha: 0.5) : t.outline)
                    : Colors.transparent,
              ),
              boxShadow: selected && !t.isDark
                  ? const [BoxShadow(color: Color(0x14000000), blurRadius: 3, offset: Offset(0, 1))]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (option.icon != null) ...[
                  Icon(option.icon, size: 16, color: selected ? t.accent : t.textSecondary),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    option.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      color: selected ? (t.isDark ? t.accent : t.textPrimary) : t.textSecondary,
                    ),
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

/// A row of a settings group whose control sits under the title: title, an
/// optional hint, then [child] across the full width.
class SettingsBlock extends StatelessWidget {
  const SettingsBlock({
    super.key,
    required this.title,
    required this.child,
    this.hint,
    this.trailing,
  });

  final String title;
  final String? hint;
  final Widget child;

  /// Shown at the end of the title line (for example a value label).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w500),
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          if (hint != null) ...[
            const SizedBox(height: 2),
            Text(hint!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
          ],
          const SizedBox(height: KdTokens.s12),
          child,
        ],
      ),
    );
  }
}

/// A [KdNavRow] with a switch; the whole row toggles it.
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.switchKey,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: KdNavRow(
      title: title,
      subtitle: subtitle,
      onTap: () => onChanged(!value),
      trailing: Switch(key: switchKey, value: value, onChanged: onChanged),
    ),
  );
}

/// Current value at the end of a row, with a chevron.
class SettingsValueChevron extends StatelessWidget {
  const SettingsValueChevron(this.value, {super.key, this.maxWidth = 120});

  final String value;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ),
        Icon(Icons.chevron_right_rounded, color: t.textTertiary),
      ],
    );
  }
}

/// A row an administrator has fixed: dimmed, not tappable, and it says who set it.
class ManagedRow extends StatelessWidget {
  const ManagedRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.note,
    this.trailing,
  });

  final IconData icon;
  final String title;

  /// Shown at the end of the row, for a control that is switched but cannot be changed.
  final Widget? trailing;

  /// The current value, shown under the title.
  final String? subtitle;

  /// Says who fixed it; "Set by your administrator" when null.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final by = note ?? l.settingsManagedBadge;
    return Semantics(
      label: [title, ?subtitle, by].join(', '),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
          child: Row(
            children: [
              Opacity(
                opacity: 0.7,
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
                  ),
                  child: Icon(icon, size: 20, color: t.textSecondary),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: text.bodyLarge!.copyWith(
                        fontWeight: FontWeight.w500,
                        color: t.textSecondary,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                    ],
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.admin_panel_settings_outlined, size: 14, color: t.textTertiary),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            by,
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: KdTokens.s12), trailing!],
            ],
          ),
        ),
      ),
    );
  }
}

/// Caption under a group of rows.
class SettingsFooter extends StatelessWidget {
  const SettingsFooter(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(KdTokens.s4, KdTokens.s8, KdTokens.s4, 0),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.textTertiary),
    ),
  );
}

/// Section title with the group under it.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.footer,
    this.trailing,
  });

  final String title;
  final List<Widget> children;
  final String? footer;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
        child: KdSectionHeader(title, trailing: trailing),
      ),
      KdListGroup(children: children),
      if (footer != null) SettingsFooter(footer!),
    ],
  );
}

/// Copy button with a 44 touch target that shows a check mark for a moment.
class TouchCopyButton extends StatefulWidget {
  const TouchCopyButton({
    super.key,
    required this.text,
    required this.tooltip,
    required this.copiedTooltip,
  });

  /// Evaluated when tapped, so a changing value is copied as shown.
  final String Function() text;
  final String tooltip;
  final String copiedTooltip;

  @override
  State<TouchCopyButton> createState() => _TouchCopyButtonState();
}

class _TouchCopyButtonState extends State<TouchCopyButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text()));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return IconButton(
      tooltip: _copied ? widget.copiedTooltip : widget.tooltip,
      onPressed: _copy,
      color: _copied ? t.success : t.textSecondary,
      icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
    );
  }
}

/// Monospace style for IDs, fingerprints and codes.
TextStyle codeTextStyle(BuildContext context) => Theme.of(context).textTheme.bodyLarge!.copyWith(
  fontFamily: 'Menlo',
  fontFamilyFallback: const ['Roboto Mono', 'SF Mono', 'monospace'],
  fontFeatures: KdTheme.tabularFigures,
  fontSize: 14.5,
  letterSpacing: 0.4,
  color: context.kd.textPrimary,
);
