import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../l10n/l10n.dart';
import 'window_host.dart';

/// Tells the system where the title bar in [child] is, so that the window moves,
/// snaps and maximizes by it like any other, and follows how the window stands.
/// The parts are marked with [TitleBarPart].
class TitleBarScope extends StatefulWidget {
  const TitleBarScope({
    super.key,
    required this.host,
    required this.viewId,
    required this.enabled,
    required this.child,
  });

  final WindowHost host;
  final int viewId;

  /// False where the system has a title bar of its own, or there is none.
  final bool enabled;
  final Widget child;

  @override
  State<TitleBarScope> createState() => _TitleBarScopeState();
}

class _TitleBarScopeState extends State<TitleBarScope> {
  final Set<_TitleBarPartState> _parts = {};
  late final StreamSubscription<WindowEvent> _events;
  TitleBarLayout _sent = const TitleBarLayout();

  bool _focused = true;
  bool _maximized = false;

  /// The button under the pointer.
  TitleBarButton? _hot;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _events = widget.host.events.listen(_onEvent);
    WidgetsBinding.instance.addPostFrameCallback(_sync);
  }

  @override
  void dispose() {
    unawaited(_events.cancel());
    super.dispose();
  }

  void _onEvent(WindowEvent event) {
    switch (event) {
      case WindowFocusChanged(:final viewId, :final focused) when viewId == widget.viewId:
        setState(() => _focused = focused);
      case WindowStateChanged(:final viewId, :final state) when viewId == widget.viewId:
        setState(() => _maximized = state == RemoteAppWindowState.maximized);
      case TitleBarButtonChanged(:final viewId, :final button, :final pressed)
          when viewId == widget.viewId:
        setState(() {
          _hot = button;
          _pressed = pressed;
        });
      default:
    }
  }

  /// Runs after every frame, which is when a part can have moved, and asks for
  /// none itself.
  void _sync(Duration _) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback(_sync);
    final layout = widget.enabled ? _measure() : const TitleBarLayout();
    if (layout == _sent) return;
    _sent = layout;
    unawaited(_send(layout));
  }

  Future<void> _send(TitleBarLayout layout) async {
    final state = await widget.host.setTitleBar(widget.viewId, layout);
    if (!mounted || state == null) return;
    if (state.focused == _focused && state.maximized == _maximized) return;
    setState(() {
      _focused = state.focused;
      _maximized = state.maximized;
    });
  }

  TitleBarLayout _measure() {
    final ratio = View.of(context).devicePixelRatio;
    final captions = <Rect>[];
    final holes = <Rect>[];
    final buttons = <TitleBarButton, Rect>{};
    for (final part in _parts) {
      final box = part.context.findRenderObject();
      if (box is! RenderBox || !box.hasSize || box.size.isEmpty) continue;
      final area = part.widget.margin.deflateRect(box.localToGlobal(Offset.zero) & box.size);
      final pixels = Rect.fromLTRB(
        (area.left * ratio).roundToDouble(),
        (area.top * ratio).roundToDouble(),
        (area.right * ratio).roundToDouble(),
        (area.bottom * ratio).roundToDouble(),
      );
      switch (part.widget.button) {
        case final button?:
          buttons[button] = pixels;
        case null:
          (part.widget.caption ? captions : holes).add(pixels);
      }
    }
    return TitleBarLayout(captions: captions, holes: holes, buttons: buttons);
  }

  @override
  Widget build(BuildContext context) => _TitleBarData(
    scope: this,
    focused: _focused,
    maximized: _maximized,
    hot: _hot,
    pressed: _pressed,
    child: widget.child,
  );
}

/// How the window of a [TitleBarScope] stands.
class _TitleBarData extends InheritedWidget {
  const _TitleBarData({
    required this.scope,
    required this.focused,
    required this.maximized,
    required this.hot,
    required this.pressed,
    required super.child,
  });

  final _TitleBarScopeState scope;
  final bool focused;
  final bool maximized;
  final TitleBarButton? hot;
  final bool pressed;

  static _TitleBarData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TitleBarData>();

  @override
  bool updateShouldNotify(_TitleBarData old) =>
      focused != old.focused ||
      maximized != old.maximized ||
      hot != old.hot ||
      pressed != old.pressed;
}

/// Marks [child] as a part of the title bar of the nearest [TitleBarScope]; it is
/// drawn as it is.
class TitleBarPart extends StatefulWidget {
  /// Moves the window, except where a hole or a button is.
  const TitleBarPart.caption({super.key, required this.child})
    : caption = true,
      button = null,
      margin = EdgeInsets.zero;

  /// Takes the pointer itself, but for a [margin] that still is caption.
  const TitleBarPart.hole({super.key, this.margin = EdgeInsets.zero, required this.child})
    : caption = false,
      button = null;

  const TitleBarPart.button(TitleBarButton this.button, {super.key, required this.child})
    : caption = false,
      margin = EdgeInsets.zero;

  final bool caption;
  final TitleBarButton? button;
  final EdgeInsets margin;
  final Widget child;

  @override
  State<TitleBarPart> createState() => _TitleBarPartState();
}

class _TitleBarPartState extends State<TitleBarPart> {
  _TitleBarScopeState? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = _TitleBarData.maybeOf(context)?.scope;
    if (scope == _scope) return;
    _scope?._parts.remove(this);
    _scope = scope?.._parts.add(this);
  }

  @override
  void dispose() {
    _scope?._parts.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The minimize, maximize and close buttons at the end of a title bar that the
/// interface draws, with the size and the colours of the ones of Windows 11.
/// Needs a [TitleBarScope] above it.
class WindowButtons extends StatelessWidget {
  const WindowButtons({super.key});

  static const double buttonWidth = 46;

  @override
  Widget build(BuildContext context) {
    final window = _TitleBarData.maybeOf(context)!;
    final bar = window.scope.widget;
    final l = context.l10n;
    // Whole pixels, so that the lines of the icons are sharp at every scale.
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final width = (buttonWidth * ratio).roundToDouble() / ratio;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final button in TitleBarButton.values)
          TitleBarPart.button(
            button,
            child: Semantics(
              container: true,
              button: true,
              label: switch (button) {
                TitleBarButton.minimize => l.appWindowButtonMinimize,
                TitleBarButton.maximize when window.maximized => l.appWindowButtonRestore,
                TitleBarButton.maximize => l.appWindowButtonMaximize,
                TitleBarButton.close => l.appWindowButtonClose,
              },
              onTap: () => unawaited(bar.host.pressTitleBarButton(bar.viewId, button)),
              child: SizedBox(width: width, child: _face(context, button, window, ratio)),
            ),
          ),
      ],
    );
  }

  Widget _face(BuildContext context, TitleBarButton button, _TitleBarData window, double ratio) {
    final t = context.kd;
    final hot = window.hot == button;
    final pressed = hot && window.pressed;
    var icon = window.focused || hot ? t.textPrimary : t.textTertiary;
    var background = Colors.transparent;
    if (MediaQuery.highContrastOf(context)) {
      icon = hot ? t.surface : t.textPrimary;
      if (hot) background = t.textPrimary;
    } else if (hot && button == TitleBarButton.close) {
      icon = Colors.white;
      background = const Color(0xFFC42B1C).withValues(alpha: pressed ? 0.9 : 1);
    } else if (hot) {
      background = t.textPrimary.withValues(alpha: pressed ? 0.05 : 0.09);
    }
    return ColoredBox(
      key: ValueKey('window-button-${button.name}'),
      color: background,
      child: CustomPaint(
        size: Size.infinite,
        painter: _WindowButtonIcon(button, window.maximized, icon, ratio),
      ),
    );
  }
}

class _WindowButtonIcon extends CustomPainter {
  _WindowButtonIcon(this.button, this.maximized, this.color, this.ratio);

  final TitleBarButton button;
  final bool maximized;
  final Color color;
  final double ratio;

  @override
  void paint(Canvas canvas, Size size) {
    double snap(double v) => (v * ratio).roundToDouble() / ratio;
    final stroke = math.max(1, ratio.round()) / ratio;
    final side = snap(10);
    final area =
        Offset(snap((size.width - side) / 2), snap((size.height - side) / 2)) & Size.square(side);
    // Lines run along the middle of their pixels.
    final box = area.deflate(stroke / 2);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = stroke;
    switch (button) {
      case TitleBarButton.minimize:
        final y = area.top + snap(side / 2) - stroke / 2;
        canvas.drawLine(Offset(area.left, y), Offset(area.right, y), paint);
      case TitleBarButton.maximize when maximized:
        final step = snap(2);
        final front = Rect.fromLTRB(box.left, box.top + step, box.right - step, box.bottom);
        canvas
          ..drawRRect(RRect.fromRectAndRadius(front, const Radius.circular(1)), paint)
          ..drawPath(
            Path()
              ..moveTo(front.left + step, box.top)
              ..lineTo(box.right - 1, box.top)
              ..arcToPoint(Offset(box.right, box.top + 1), radius: const Radius.circular(1))
              ..lineTo(box.right, front.bottom - step),
            paint,
          );
      case TitleBarButton.maximize:
        canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(1)), paint);
      case TitleBarButton.close:
        canvas
          ..drawLine(area.topLeft, area.bottomRight, paint)
          ..drawLine(area.topRight, area.bottomLeft, paint);
    }
  }

  @override
  bool shouldRepaint(_WindowButtonIcon old) =>
      old.button != button ||
      old.maximized != maximized ||
      old.color != color ||
      old.ratio != ratio;
}
