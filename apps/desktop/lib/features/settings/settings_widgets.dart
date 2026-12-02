import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

/// Below this width a setting stacks its control under the title.
const double _kStackBreakpoint = 540;

/// Section with a caption above a card; [children] are separated by hairlines.
class SettingsSection extends StatelessWidget {
  const SettingsSection({super.key, required this.title, required this.children, this.trailing});

  final String title;
  final List<Widget> children;

  /// Shown at the end of the caption row, for example a lock mark.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(title, trailing: trailing),
        KdCard(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s20, vertical: KdTokens.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) Divider(color: t.outline),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One setting: title and hint on the left, the control on the right. When
/// narrow, or with [block], the control sits below the text.
class SettingTile extends StatelessWidget {
  const SettingTile({
    super.key,
    required this.title,
    required this.child,
    this.hint,
    this.block = false,
  });

  final String title;
  final String? hint;
  final Widget child;

  /// Always put the control below the text and let it use the full width.
  final bool block;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      if (!block && c.maxWidth >= _kStackBreakpoint) {
        return KdSettingRow(title: title, subtitle: hint, trailing: child);
      }
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w500)),
            if (hint != null) ...[
              const SizedBox(height: 2),
              Text(hint!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
            ],
            const SizedBox(height: KdTokens.s12),
            // A control that is wider than the space shrinks instead of overflowing.
            if (block)
              child
            else
              Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: child,
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// [KdSegmented] as one keyboard stop: Tab focuses it, Left/Right (or Up/Down)
/// change the selection, and a focus ring shows where the keyboard is.
class SettingsSegmented<T> extends StatefulWidget {
  const SettingsSegmented({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  /// Spoken name of the control.
  final String label;
  final T value;
  final List<KdSegment<T>> options;
  final ValueChanged<T> onChanged;

  @override
  State<SettingsSegmented<T>> createState() => _SettingsSegmentedState<T>();
}

class _SettingsSegmentedState<T> extends State<SettingsSegmented<T>> {
  final FocusNode _focus = FocusNode(debugLabel: 'settings-segmented');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() => _focused = _focus.hasFocus));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final delta = (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowUp)
        ? -1
        : (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown ? 1 : 0);
    if (delta == 0) return KeyEventResult.ignored;
    final i = widget.options.indexWhere((o) => o.value == widget.value);
    final next = (i + delta).clamp(0, widget.options.length - 1);
    if (next != i) widget.onChanged(widget.options[next].value);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      container: true,
      label: widget.label,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: AnimatedContainer(
          duration: KdTokens.fast,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            border: Border.all(color: _focused ? t.accent : Colors.transparent, width: 2),
          ),
          child: KdSegmented<T>(
            value: widget.value,
            options: widget.options,
            onChanged: (v) {
              _focus.requestFocus();
              widget.onChanged(v);
            },
          ),
        ),
      ),
    );
  }
}

/// A toggle chip for one permission. A [locked] chip is always on.
class PermissionToggleChip extends StatelessWidget {
  const PermissionToggleChip({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onChanged,
    this.locked = false,
    this.lockedTooltip,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool locked;
  final String? lockedTooltip;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final fg = selected ? t.accent : t.textSecondary;
    final chip = Semantics(
      container: true,
      toggled: selected,
      enabled: !locked,
      label: label,
      child: Material(
        color: selected ? t.accentSoft : t.surface,
        shape: StadiumBorder(
          side: BorderSide(color: selected ? t.accent.withValues(alpha: 0.5) : t.outlineStrong),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: locked ? null : () => onChanged(!selected),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(selected ? Icons.check_rounded : icon, size: 16, color: fg),
                const SizedBox(width: 6),
                Text(label, style: text.labelLarge!.copyWith(color: selected ? t.textPrimary : fg)),
                if (locked) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.lock_outline_rounded, size: 13, color: t.textTertiary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return locked && lockedTooltip != null ? Tooltip(message: lockedTooltip!, child: chip) : chip;
  }
}
