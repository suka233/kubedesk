import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Header and frame around a side or bottom panel of the session.
class SessionPanelFrame extends StatelessWidget {
  const SessionPanelFrame({
    super.key,
    required this.title,
    required this.icon,
    required this.onClose,
    required this.child,
    this.titleWidget,
  });

  final String title;

  /// Stands in for the title where it has more to say than a line of text; the
  /// [title] is still its name.
  final Widget? titleWidget;
  final IconData icon;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ColoredBox(
      color: t.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 38,
            padding: const EdgeInsets.only(left: 14, right: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: t.outline)),
            ),
            child: Row(
              children: [
                Icon(icon, size: 16, color: t.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child:
                      titleWidget ??
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                ),
                KdIconButton(
                  icon: Icons.close_rounded,
                  tooltip: context.l10n.sessionClosePanel,
                  size: 28,
                  iconSize: 16,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Draggable divider between the picture and a panel.
///
/// [axis] is the direction in which the divider moves: [Axis.horizontal] for a
/// vertical bar (resizes a width), [Axis.vertical] for a horizontal bar
/// (resizes a height). [onDelta] receives the movement in pixels (positive
/// towards the right / bottom). Arrow keys move it by 16 pixels.
class SessionSplitter extends StatefulWidget {
  const SessionSplitter({super.key, required this.axis, required this.onDelta});

  final Axis axis;
  final ValueChanged<double> onDelta;

  @override
  State<SessionSplitter> createState() => _SessionSplitterState();
}

class _SessionSplitterState extends State<SessionSplitter> {
  bool _hover = false;
  bool _drag = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final horizontalMove = widget.axis == Axis.horizontal;
    final active = _hover || _drag || _focus;
    final line = AnimatedContainer(
      duration: KdTokens.fast,
      width: horizontalMove ? (active ? 3 : 1) : double.infinity,
      height: horizontalMove ? double.infinity : (active ? 3 : 1),
      color: active ? t.accent : t.outline,
    );
    return Semantics(
      label: context.l10n.sessionResizePanel,
      child: Focus(
        onFocusChange: (v) => setState(() => _focus = v),
        onKeyEvent: (node, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          final back = horizontalMove ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowUp;
          final forward = horizontalMove
              ? LogicalKeyboardKey.arrowRight
              : LogicalKeyboardKey.arrowDown;
          if (key == back) {
            widget.onDelta(-16);
            return KeyEventResult.handled;
          }
          if (key == forward) {
            widget.onDelta(16);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: MouseRegion(
          cursor: horizontalMove ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => setState(() => _drag = true),
            onPanEnd: (_) => setState(() => _drag = false),
            onPanCancel: () => setState(() => _drag = false),
            onPanUpdate: (d) => widget.onDelta(horizontalMove ? d.delta.dx : d.delta.dy),
            child: ColoredBox(
              color: t.surface,
              child: SizedBox(
                width: horizontalMove ? 7 : null,
                height: horizontalMove ? null : 7,
                child: Center(child: line),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
