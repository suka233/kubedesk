import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import '../session/session_notice.dart';
import 'annotation_live.dart';

String annotationToolLabel(AppLocalizations l, AnnotationTool tool) => switch (tool) {
  AnnotationTool.pen => l.annotateToolPen,
  AnnotationTool.highlighter => l.annotateToolHighlighter,
  AnnotationTool.arrow => l.annotateToolArrow,
  AnnotationTool.rectangle => l.annotateToolRectangle,
  AnnotationTool.eraser => l.annotateToolEraser,
};

/// The picture of [tool] for a button, in [color]. The framework has no eraser,
/// and its highlighter looks like a torch, so those two are painted.
Widget annotationToolIcon(AnnotationTool tool, Color color) => switch (tool) {
  AnnotationTool.pen => Icon(Icons.edit_rounded, size: 18, color: color),
  AnnotationTool.highlighter => CustomPaint(
    size: const Size(18, 18),
    painter: _HighlighterIcon(color),
  ),
  AnnotationTool.arrow => Icon(Icons.arrow_outward_rounded, size: 18, color: color),
  AnnotationTool.rectangle => Icon(Icons.crop_square_rounded, size: 18, color: color),
  AnnotationTool.eraser => CustomPaint(size: const Size(18, 18), painter: _EraserIcon(color)),
};

/// A slanted marker with a chisel tip, over the band of colour it leaves.
class _HighlighterIcon extends CustomPainter {
  const _HighlighterIcon(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    // The band the marker leaves, under it.
    canvas.drawLine(
      const Offset(2.5, 15.5),
      const Offset(9.5, 15.5),
      Paint()
        ..color = color.withValues(alpha: 0.4)
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    canvas
      ..save()
      ..translate(10.2, 7.2)
      ..rotate(-math.pi / 4);
    final body = RRect.fromRectAndRadius(
      const Rect.fromLTRB(-1.5, -3.4, 8.5, 3.4),
      const Radius.circular(1.6),
    );
    final tip = Path()
      ..moveTo(-1.5, -3.4)
      ..lineTo(-5.6, -1.5)
      ..lineTo(-5.6, 1.5)
      ..lineTo(-1.5, 3.4)
      ..close();
    canvas
      ..drawRRect(body, line)
      ..drawPath(tip, line)
      ..restore();
  }

  @override
  bool shouldRepaint(_HighlighterIcon old) => old.color != color;
}

/// A slanted eraser: a rounded block with its lower end set off by a line.
class _EraserIcon extends CustomPainter {
  const _EraserIcon(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(-math.pi / 4);
    final body = RRect.fromRectAndRadius(
      const Rect.fromLTRB(-8, -4.5, 8, 4.5),
      const Radius.circular(2.2),
    );
    canvas
      ..drawRRect(body, line)
      ..drawLine(const Offset(-2.5, -4.5), const Offset(-2.5, 4.5), line)
      ..drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTRB(-8, -4.5, -2.5, 4.5),
          const Radius.circular(2.2),
        ),
        Paint()..color = color.withValues(alpha: 0.35),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_EraserIcon old) => old.color != color;
}

String annotationColorLabel(AppLocalizations l, AnnotationColor color) => switch (color) {
  AnnotationColor.mine => l.annotateColorMine,
  AnnotationColor.red => l.annotateColorRed,
  AnnotationColor.yellow => l.annotateColorYellow,
  AnnotationColor.green => l.annotateColorGreen,
  AnnotationColor.blue => l.annotateColorBlue,
  AnnotationColor.white => l.annotateColorWhite,
};

String annotationThicknessLabel(AppLocalizations l, AnnotationThickness value) => switch (value) {
  AnnotationThickness.thin => l.annotateWidthThin,
  AnnotationThickness.medium => l.annotateWidthMedium,
  AnnotationThickness.thick => l.annotateWidthThick,
};

/// The annotation button of the session toolbar.
///
/// It is only built where the other side takes annotations and this session may
/// use them ([AnnotationLive.offered]); while the other side is not ready for a
/// moment it stays, greyed out, and says so. Pressed, it turns annotation on or
/// off.
class AnnotationToolbarControl extends StatelessWidget {
  const AnnotationToolbarControl({super.key, required this.live, required this.onChanged});

  final AnnotationLive live;

  /// Called after the button turned annotation on or off.
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (!live.offered && !live.active) return const SizedBox.shrink();
      final l = context.l10n;
      final on = live.active;
      final ready = live.usable || on;
      final tip = on
          ? '${l.annotateExit}\n${l.annotateExitHint}'
          : ready
          ? '${l.annotateEntry}\n${l.annotateEntryHint}'
          : '${l.annotateEntry}\n${l.annotateUnavailable}';
      return KdIconButton(
        key: const ValueKey('annotate-toolbar-button'),
        icon: on ? Icons.draw_rounded : Icons.draw_outlined,
        tooltip: tip,
        selected: on,
        onPressed: ready
            ? () {
                live.toggle();
                onChanged(live.active);
              }
            : null,
      );
    },
  );
}

/// The floating tool bar over the picture while annotation is on: the tools, the
/// colours, how thick, whether marks fade, clear and close. On a narrow window
/// its groups wrap onto a second line.
class AnnotationBar extends StatelessWidget {
  const AnnotationBar({super.key, required this.live, this.scopeNode, this.onClose});

  final AnnotationLive live;
  final FocusScopeNode? scopeNode;

  /// Called after the user closed annotation, to give the picture the keyboard.
  final VoidCallback? onClose;

  void _close() {
    live.exit();
    onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    return Semantics(
      container: true,
      label: l.annotateBarLabel,
      child: FocusScope(
        node: scopeNode,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
            _close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          key: const ValueKey('annotate-bar'),
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(KdTokens.rDialog),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: live,
            builder: (context, _) => Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 6,
              children: [
                _Group(children: [_tools(context), _clear(context)]),
                _Group(
                  key: const ValueKey('annotate-colors'),
                  children: [
                    for (final c in AnnotationColor.values)
                      if (c != AnnotationColor.mine || live.hasMine) _swatch(context, c),
                  ],
                ),
                _Group(
                  key: const ValueKey('annotate-widths'),
                  children: [for (final w in AnnotationThickness.values) _thickness(context, w)],
                ),
                _fade(context),
                _closeButton(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tools(BuildContext context) {
    final l = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final tool in AnnotationTool.values)
          _BarButton(
            key: ValueKey('annotate-tool-${tool.name}'),
            label: annotationToolLabel(l, tool),
            hint: tool == AnnotationTool.eraser ? l.annotateToolEraserHint : null,
            selected: live.tool == tool,
            onPressed: () => live.setTool(tool),
            builder: (fg) => annotationToolIcon(tool, fg),
          ),
      ],
    );
  }

  Widget _clear(BuildContext context) {
    final l = context.l10n;
    // Where everybody's marks are on the same whiteboard, clearing one's own and
    // clearing all of them are two things.
    if (live.shared) return _ClearMenu(live: live);
    return _BarButton(
      key: const ValueKey('annotate-clear'),
      label: l.annotateClear,
      hint: l.annotateClearHint,
      onPressed: live.usable ? () => live.clear() : null,
      builder: (fg) => Icon(Icons.delete_sweep_rounded, size: 18, color: fg),
    );
  }

  Widget _swatch(BuildContext context, AnnotationColor color) {
    final l = context.l10n;
    final t = context.kd;
    final selected = live.color == color;
    // A check says which is chosen, so colour alone is not what tells.
    final fill = live.colorOf(color);
    final light = fill.computeLuminance() > 0.5;
    return _BarButton(
      key: ValueKey('annotate-color-${color.name}'),
      label: annotationColorLabel(l, color),
      selected: selected,
      onPressed: () => live.setColor(color),
      builder: (_) => Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: fill,
          shape: BoxShape.circle,
          border: Border.all(color: t.outlineStrong),
        ),
        child: selected
            ? Icon(Icons.check_rounded, size: 14, color: light ? Colors.black87 : Colors.white)
            : null,
      ),
    );
  }

  Widget _thickness(BuildContext context, AnnotationThickness value) {
    final l = context.l10n;
    final size = switch (value) {
      AnnotationThickness.thin => 4.0,
      AnnotationThickness.medium => 8.0,
      AnnotationThickness.thick => 13.0,
    };
    return _BarButton(
      key: ValueKey('annotate-width-${value.name}'),
      label: annotationThicknessLabel(l, value),
      selected: live.thickness == value,
      onPressed: () => live.setThickness(value),
      builder: (fg) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
      ),
    );
  }

  Widget _fade(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final seconds = AnnotationLive.fadeDelay.inSeconds;
    final on = live.fade;
    final label = l.annotateFade(seconds);
    return Tooltip(
      message: l.annotateFadeHint(seconds),
      child: Semantics(
        key: const ValueKey('annotate-fade'),
        toggled: on,
        button: true,
        label: label,
        child: KdHover(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => InkWell(
            onTap: () => live.setFade(!on),
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              height: KdTokens.compactControlHeight + 4,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: on
                    ? t.accentSoft
                    : hovered
                    ? Color.alphaBlend(t.textPrimary.withValues(alpha: 0.07), t.surfaceSunken)
                    : t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    on ? Icons.check_rounded : Icons.timer_outlined,
                    size: 16,
                    color: on ? t.accent : t.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      fontSize: 13,
                      color: on ? t.textPrimary : t.textSecondary,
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

  Widget _closeButton(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Tooltip(
      message: l.annotateCloseTip,
      child: Semantics(
        key: const ValueKey('annotate-close'),
        button: true,
        label: l.annotateCloseTip,
        child: KdHover(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => InkWell(
            onTap: _close,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              height: KdTokens.compactControlHeight + 4,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: hovered ? t.accentHover : t.accent,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.close_rounded, size: 16, color: t.onAccent),
                  const SizedBox(width: 6),
                  Text(
                    l.annotateCloseLabel,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      fontSize: 13,
                      color: t.onAccent,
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

/// The clear button of a shared whiteboard: it opens two choices, clear my own
/// marks (anybody may) and clear all of them (whoever operates, and the person at
/// the controlled computer). The second says, in words, why it is greyed out
/// when this viewer may not, instead of leaving them to guess.
class _ClearMenu extends StatelessWidget {
  const _ClearMenu({required this.live});

  final AnnotationLive live;

  static String blockedText(AppLocalizations l, AnnotationLive live) {
    final holder = live.clearAllHolder;
    return switch (live.clearAllBlock) {
      ClearAllBlock.none => l.annotateClearAllHint,
      ClearAllBlock.other => l.annotateClearAllOther(
        holder == null ? '' : participantName(l, holder),
      ),
      ClearAllBlock.local => l.annotateClearAllLocal,
      ClearAllBlock.idle => l.annotateClearAllIdle,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final usable = live.usable;
    final allowed = usable && live.clearAllBlock == ClearAllBlock.none;
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary);
    // The toolbar's menu theme colours every row alike; one that cannot be used
    // has to look it.
    final dimmed = ButtonStyle(
      foregroundColor: WidgetStatePropertyAll(t.textTertiary),
      iconColor: WidgetStatePropertyAll(t.textTertiary),
    );
    Widget row(String title, String note, {TextStyle? noteStyle}) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title),
          Text(note, style: noteStyle ?? small),
        ],
      ),
    );
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('annotate-clear-mine'),
          leadingIcon: const Icon(Icons.person_outline_rounded),
          onPressed: usable ? () => unawaited(live.clearMine()) : null,
          child: row(l.annotateClearMine, l.annotateClearMineHint),
        ),
        MenuItemButton(
          key: const ValueKey('annotate-clear-all'),
          leadingIcon: const Icon(Icons.delete_sweep_rounded),
          onPressed: allowed ? () => unawaited(live.clear()) : null,
          style: allowed ? null : dimmed,
          child: Semantics(
            // Said once, whole: what it does, or why it cannot be done.
            label: allowed ? l.annotateClearAll : '${l.annotateClearAll}. ${blockedText(l, live)}',
            excludeSemantics: true,
            child: row(l.annotateClearAll, blockedText(l, live)),
          ),
        ),
      ],
      builder: (context, controller, _) => _BarButton(
        key: const ValueKey('annotate-clear'),
        label: l.annotateClearMenu,
        hint: l.annotateClearMenuHint,
        selected: controller.isOpen,
        width: KdTokens.compactControlHeight + 14,
        onPressed: usable ? () => controller.isOpen ? controller.close() : controller.open() : null,
        builder: (fg) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_sweep_rounded, size: 18, color: fg),
            Icon(Icons.arrow_drop_down_rounded, size: 16, color: fg),
          ],
        ),
      ),
    );
  }
}

/// A well that holds a few related buttons.
class _Group extends StatelessWidget {
  const _Group({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      color: context.kd.surfaceSunken,
      borderRadius: BorderRadius.circular(KdTokens.rControl),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: children),
  );
}

/// A square button of the bar: a tool, a colour or a thickness. Selected ones are
/// filled and have the accent colour; one that cannot be used is dimmed.
class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.builder,
    this.hint,
    this.selected = false,
    this.width = KdTokens.compactControlHeight,
  });

  final String label;
  final String? hint;
  final bool selected;
  final VoidCallback? onPressed;
  final double width;

  /// The picture on the button, given the colour its glyph should have.
  final Widget Function(Color foreground) builder;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final enabled = onPressed != null;
    final fg = !enabled
        ? t.textTertiary
        : selected
        ? t.accent
        : t.textSecondary;
    return Tooltip(
      message: hint == null ? label : '$label\n$hint',
      child: KdHover(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => Semantics(
          button: true,
          selected: selected,
          enabled: enabled,
          label: label,
          child: InkResponse(
            onTap: onPressed,
            radius: 20,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              width: width,
              height: KdTokens.compactControlHeight,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? t.accentSoft
                    : hovered && enabled
                    ? t.textPrimary.withValues(alpha: 0.07)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
              child: Opacity(opacity: enabled ? 1 : 0.5, child: builder(fg)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The note under the toolbar that says why annotation ended by itself, or that
/// the marks did not get through. Never a dialog: the session stays in use. It
/// goes away by itself after a while.
class AnnotationNotice extends StatefulWidget {
  const AnnotationNotice({super.key, required this.live});

  final AnnotationLive live;

  @override
  State<AnnotationNotice> createState() => _AnnotationNoticeState();
}

class _AnnotationNoticeState extends State<AnnotationNotice> {
  Timer? _timer;
  int? _armed;

  @override
  void initState() {
    super.initState();
    widget.live.addListener(_arm);
    _arm();
  }

  @override
  void didUpdateWidget(AnnotationNotice old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) {
      old.live.removeListener(_arm);
      widget.live.addListener(_arm);
      _armed = null;
      _arm();
    }
  }

  @override
  void dispose() {
    widget.live.removeListener(_arm);
    _timer?.cancel();
    super.dispose();
  }

  /// Counts the time again for each new note.
  void _arm() {
    final live = widget.live;
    if (live.noticeSerial == _armed) return;
    _armed = live.noticeSerial;
    _timer?.cancel();
    _timer = live.notice == null ? null : Timer(AnnotationLive.noticeTime, live.dismissNotice);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.live,
    builder: (context, _) {
      final kind = widget.live.notice;
      return SessionNoticeSwitcher(
        child: kind == null
            ? null
            : _NoticeCard(
                key: ValueKey('session-annotation-notice-${kind.name}'),
                kind: kind,
                onDismiss: widget.live.dismissNotice,
              ),
      );
    },
  );
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({super.key, required this.kind, required this.onDismiss});

  final AnnotationNoticeKind kind;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final (tone, icon, text) = switch (kind) {
      AnnotationNoticeKind.remoteCleared => (
        KdTone.accent,
        Icons.layers_clear_rounded,
        l.annotateNoticeCleared,
      ),
      AnnotationNoticeKind.remoteClosed => (
        KdTone.warning,
        Icons.draw_outlined,
        l.annotateNoticeClosed,
      ),
      AnnotationNoticeKind.revoked => (
        KdTone.warning,
        Icons.block_rounded,
        l.annotateNoticeRevoked,
      ),
      AnnotationNoticeKind.clearDenied => (
        KdTone.warning,
        Icons.lock_outline_rounded,
        l.annotateNoticeClearDenied,
      ),
      AnnotationNoticeKind.sendFailed => (
        KdTone.danger,
        Icons.error_outline_rounded,
        l.annotateNoticeFailed,
      ),
    };
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: SessionNoticeCard(
        tone: tone,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: tone.foreground(t)),
            const SizedBox(width: 10),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            KdIconButton(
              key: const ValueKey('session-annotation-notice-dismiss'),
              icon: Icons.close_rounded,
              tooltip: l.annotateNoticeDismiss,
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}
