import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/app_windows/app_window_island.dart';
import '../session/app_windows/app_window_presence.dart';

/// The choice of how the island at the top of a remote app's window looks while it is
/// collapsed, each with a small window that has it.
class IslandStyleOptions extends StatelessWidget {
  const IslandStyleOptions({super.key, required this.value, required this.onChanged});

  final AppIslandStyle value;
  final ValueChanged<AppIslandStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Semantics(
      container: true,
      label: l.appIslandStyle,
      child: FocusTraversalGroup(
        child: Row(
          children: [
            for (final (i, (style, title, hint)) in [
              (AppIslandStyle.capsule, l.appIslandStyleCapsule, l.settingsIslandCapsuleHint),
              (AppIslandStyle.bar, l.appIslandStyleBar, l.settingsIslandBarHint),
            ].indexed) ...[
              if (i > 0) const SizedBox(width: KdTokens.s12),
              Expanded(
                child: _StyleOption(
                  key: ValueKey('settings-island-style-${style.name}'),
                  style: style,
                  title: title,
                  hint: hint,
                  selected: value == style,
                  onSelected: () => onChanged(style),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StyleOption extends StatefulWidget {
  const _StyleOption({
    super.key,
    required this.style,
    required this.title,
    required this.hint,
    required this.selected,
    required this.onSelected,
  });

  final AppIslandStyle style;
  final String title;
  final String hint;
  final bool selected;
  final VoidCallback onSelected;

  @override
  State<_StyleOption> createState() => _StyleOptionState();
}

class _StyleOptionState extends State<_StyleOption> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final selected = widget.selected;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      label: widget.title,
      hint: widget.hint,
      child: ExcludeSemantics(
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          onShowHoverHighlight: (v) => setState(() => _hovered = v),
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onSelected();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSelected,
            child: AnimatedContainer(
              duration: KdTokens.fast,
              padding: const EdgeInsets.all(KdTokens.s12),
              decoration: BoxDecoration(
                color: selected ? t.accentSoft : (_hovered ? t.surfaceSunken : Colors.transparent),
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(
                  color: _focused
                      ? t.accent
                      : (selected ? t.accent.withValues(alpha: 0.6) : t.outline),
                  width: 1.5,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Preview(style: widget.style),
                  const SizedBox(height: KdTokens.s12),
                  Row(
                    children: [
                      Icon(
                        selected
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                        color: selected ? t.accent : t.textTertiary,
                      ),
                      const SizedBox(width: KdTokens.s8),
                      Expanded(
                        child: Text(
                          widget.title,
                          style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Padding(
                    padding: const EdgeInsets.only(left: 18 + KdTokens.s8),
                    child: Text(
                      widget.hint,
                      style: text.bodySmall!.copyWith(color: t.textSecondary),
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

/// The top of a window, with the island itself on it.
class _Preview extends StatelessWidget {
  const _Preview({required this.style});

  final AppIslandStyle style;

  static void _nothing() {}

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    Widget line(double width) => FractionallySizedBox(
      widthFactor: width,
      child: Container(
        height: 5,
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(color: t.outline, borderRadius: BorderRadius.circular(3)),
      ),
    );
    return IgnorePointer(
      child: ExcludeFocus(
        child: Container(
          height: 84,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(KdTokens.rSmall),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(KdTokens.rSmall),
            border: Border.all(color: t.outlineStrong),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 36,
                    decoration: BoxDecoration(
                      color: t.surfaceSunken,
                      border: Border(bottom: BorderSide(color: t.outline)),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 11, 12, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [line(0.72), line(0.5)],
                      ),
                    ),
                  ),
                ],
              ),
              // As in a window of the usual width: in one as narrow as this the island keeps
              // away from the corners, and is not in the middle.
              OverflowBox(
                minWidth: 480,
                maxWidth: 480,
                child: AppWindowIsland(
                  presence: AppWindowPresence.foreground,
                  style: style,
                  appName: '',
                  onDragStart: _nothing,
                  onMinimize: _nothing,
                  onToggleMaximize: _nothing,
                  onClose: _nothing,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
