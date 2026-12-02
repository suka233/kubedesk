import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../l10n/l10n.dart';
import '../session/session_live.dart';
import '../session/view_controller.dart';
import 'collab_labels.dart';
import 'collab_paint.dart';
import 'ink_paint.dart';
import 'session_collab.dart';
import 'session_ink.dart';

/// The picture's size when it is the one the ink was drawn for: the display on screen, laid out
/// at its own size. Empty while the two disagree for a frame, so that nothing is drawn in the
/// wrong place and then jumps.
Size inkRemote(SessionLive live, Size laidOut) {
  final shown = live.currentDisplay;
  if (shown == null) return Size.zero;
  final size = Size(shown.width.toDouble(), shown.height.toDouble());
  return size == laidOut ? size : Size.zero;
}

/// The ink of the others over the picture: strokes that follow it as it is zoomed and moved, and
/// the names of those who are drawing at the tips of their pens. It only looks: it takes no touch
/// and tells screen readers nothing (the drawing of a stroke is no news).
class InkLayer extends StatefulWidget {
  const InkLayer({
    super.key,
    required this.ink,
    required this.live,
    required this.view,
    this.collab,
  });

  final SessionInk ink;
  final SessionLive live;
  final RemoteViewController view;

  /// Tells who the authors are (their names and colours).
  final SessionCollab? collab;

  @override
  State<InkLayer> createState() => _InkLayerState();
}

class _InkLayerState extends State<InkLayer> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  TagPainter _tags = TagPainter();
  TextStyle? _tagFont;

  SessionInk get _ink => widget.ink;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => _frame());
    _ink.addListener(_wake);
    _wake();
  }

  @override
  void didUpdateWidget(InkLayer old) {
    super.didUpdateWidget(old);
    if (old.ink != widget.ink) {
      old.ink.removeListener(_wake);
      _ink.addListener(_wake);
      _wake();
    }
  }

  @override
  void dispose() {
    _ink.removeListener(_wake);
    _ticker.dispose();
    super.dispose();
  }

  /// Something that changes with time appeared: frames are needed until it has settled.
  void _wake() {
    if (_ink.animating && !_ticker.isActive && mounted) unawaited(_ticker.start());
  }

  void _frame() {
    _ink.advance();
    if (!_ink.animating && _ticker.isActive) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final font = Theme.of(context).textTheme.labelMedium;
    if (font != _tagFont) {
      _tagFont = font;
      _tags = TagPainter(font ?? const TextStyle());
    }
    final reduced = MediaQuery.disableAnimationsOf(context);
    _ink.reducedMotion = reduced;
    final view = widget.view;
    final live = widget.live;
    final collab = widget.collab;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: InkPainter(
              ink: _ink,
              rect: () => view.picture,
              remote: () => inkRemote(live, view.remote),
              display: () => live.currentDisplay?.id,
              repaint: Listenable.merge([view, live.displays, live.activeDisplay]),
              labels: collab == null
                  ? null
                  : InkLabels(
                      tags: _tags,
                      brightness: Theme.of(context).brightness,
                      personOf: collab.person,
                      nameOf: (p) => participantName(l, p),
                    ),
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

/// The ink inside the magnifier: the same strokes, bigger, round the point the ring shows. Without names (the ring is small, and the picture on the screen has them).
class InkInLoupe extends StatelessWidget {
  const InkInLoupe({
    super.key,
    required this.ink,
    required this.live,
    required this.view,
    required this.picture,
    required this.repaint,
  });

  final SessionInk ink;
  final SessionLive live;
  final RemoteViewController view;

  /// Where the picture lies inside the ring.
  final Rect Function() picture;
  final Listenable repaint;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      painter: InkPainter(
        ink: ink,
        rect: picture,
        remote: () => inkRemote(live, view.remote),
        display: () => live.currentDisplay?.id,
        repaint: Listenable.merge([repaint, live.displays, live.activeDisplay]),
      ),
      size: Size.infinite,
    ),
  );
}
