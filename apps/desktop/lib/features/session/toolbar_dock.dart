import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Space kept between the toolbar and the sides of the window.
const double kToolbarEdgeGap = 12;

/// Size of the part of the handle that can be grabbed. The bar drawn in it is
/// thinner, so that it is easy to hit.
const Size kToolbarHandleSize = Size(44, 14);

/// The pointer has to rest in this area around the handle to bring the toolbar
/// out. Everywhere else along the top edge the pointer belongs to the picture.
const Size kToolbarRevealSize = Size(160, 14);

/// How long the pointer rests on the handle before the toolbar comes out, and
/// how long the toolbar stays once the pointer left it.
const Duration kToolbarRevealDwell = Duration(milliseconds: 250);
const Duration kToolbarHideDelay = Duration(milliseconds: 900);

/// Reports a drag along the top edge. [onUpdate] gets the distance moved to the
/// right since the last call, in logical pixels.
class ToolbarDrag {
  const ToolbarDrag({required this.onStart, required this.onUpdate, required this.onEnd});

  final VoidCallback onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;
}

/// Turns horizontal drags on [child] into [ToolbarDrag] calls, and a click
/// into [onTap].
class _Draggable extends StatelessWidget {
  const _Draggable({
    required this.drag,
    required this.child,
    this.grabbing = false,
    this.onTap,
  });

  final ToolbarDrag drag;
  final bool grabbing;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: grabbing ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      // A click is told apart from a drag only after some distance; what is
      // moved then still follows the pointer from where it went down.
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (_) => drag.onStart(),
      onHorizontalDragUpdate: (details) => drag.onUpdate(details.delta.dx),
      onHorizontalDragEnd: (_) => drag.onEnd(),
      onHorizontalDragCancel: drag.onEnd,
      child: child,
    ),
  );
}

/// The small bar at the top edge that stands for the tucked-away toolbar. It
/// can be dragged along the edge, and a click on it brings the toolbar out;
/// clicks on it do not reach the picture.
class ToolbarHandle extends StatelessWidget {
  const ToolbarHandle({
    super.key,
    required this.shown,
    required this.drag,
    required this.onTap,
    this.grabbing = false,
  });

  /// The bar is drawn only while the toolbar is tucked away.
  final bool shown;
  final ToolbarDrag drag;
  final VoidCallback onTap;
  final bool grabbing;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    // The toolbar covers the handle while it is out.
    ignoring: !shown,
    child: _Draggable(
      drag: drag,
      grabbing: grabbing,
      onTap: onTap,
      child: SizedBox.fromSize(
        size: kToolbarHandleSize,
        child: Center(
          child: AnimatedOpacity(
            duration: KdTokens.medium,
            opacity: shown ? 1 : 0,
            child: Container(
              key: const ValueKey('session-toolbar-handle'),
              width: 44,
              height: 5,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(99),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 3)],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The area around the handle in which resting the pointer brings the toolbar
/// out. It only watches the pointer: clicks and moves go on to what is behind.
class ToolbarRevealZone extends StatelessWidget {
  const ToolbarRevealZone({
    super.key,
    required this.onEnter,
    required this.onExit,
    this.width,
    this.topInset = 0,
  });

  final VoidCallback onEnter;
  final VoidCallback onExit;

  /// The width of the area; [kToolbarRevealSize] where null (at the edge of
  /// the window it is cut short).
  final double? width;

  /// How much of the area's top is left out, for a window whose very edge
  /// belongs to something else (the tab strip in full screen).
  final double topInset;

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    hitTestBehavior: HitTestBehavior.translucent,
    onEnter: (_) => onEnter(),
    onExit: (_) => onExit(),
    child: SizedBox(
      key: const ValueKey('session-toolbar-reveal-zone'),
      width: width ?? kToolbarRevealSize.width,
      height: kToolbarRevealSize.height - topInset,
    ),
  );
}

/// The grip at the left end of the toolbar, to move it along the top edge.
class ToolbarGrip extends StatelessWidget {
  const ToolbarGrip({super.key, required this.drag});

  final ToolbarDrag drag;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.l10n.sessionToolbarDrag,
    child: _Draggable(
      drag: drag,
      child: SizedBox(
        key: const ValueKey('session-toolbar-grip'),
        width: 20,
        height: 34,
        child: Icon(Icons.drag_indicator_rounded, size: 18, color: context.kd.textTertiary),
      ),
    ),
  );
}
