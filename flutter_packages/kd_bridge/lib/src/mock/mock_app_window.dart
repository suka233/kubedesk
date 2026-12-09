import 'dart:math' as math;
import 'dart:ui' as ui;

import '../api/app_view_windows.dart';

/// How the simulated windows of a remote application are drawn.
class MockAppWindowStyle {
  const MockAppWindowStyle({
    this.fontFamily,
    this.chinese = false,
    this.cornerRadiusPoints = 16,
    this.dark = false,
  });

  final String? fontFamily;
  final bool chinese;

  /// The real corners of the windows, in points. What is outside them is black,
  /// as it is in a capture of a window.
  final double cornerRadiusPoints;
  final bool dark;
}

/// Draws the picture the other computer would send for the window [top]: the
/// rectangle of the window's pixel space that [AppViewWindow.captureRect] names, on
/// black (the stage), with the window and the menus [children] that belong to it
/// where they are. The size of the picture is that rectangle.
ui.Image paintMockAppWindow(
  AppViewWindow top,
  List<AppViewWindow> children,
  MockAppWindowStyle style,
) {
  final capture = top.captureRect;
  final width = math.max(1, capture.width.round());
  final height = math.max(1, capture.height.round());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = _Paint(canvas, style);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF000000),
  );
  canvas.save();
  canvas.translate(-capture.left, -capture.top);
  paint.window(top);
  for (final child in children) {
    paint.popup(top.contentRectOf(child), top.pixelsPerPoint);
  }
  canvas.restore();
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}

class _Paint {
  _Paint(this.canvas, this.style);

  final ui.Canvas canvas;
  final MockAppWindowStyle style;

  ui.Color get _chrome => style.dark ? const ui.Color(0xFF2B2B2E) : const ui.Color(0xFFEDEDEF);
  ui.Color get _body => style.dark ? const ui.Color(0xFF1E1E20) : const ui.Color(0xFFFFFFFF);
  ui.Color get _side => style.dark ? const ui.Color(0xFF262629) : const ui.Color(0xFFF4F4F6);
  ui.Color get _ink => style.dark ? const ui.Color(0xFFF2F2F4) : const ui.Color(0xFF1D1D1F);
  ui.Color get _soft => style.dark ? const ui.Color(0xFF3A3A3E) : const ui.Color(0xFFE3E3E6);

  void window(AppViewWindow w) {
    final s = w.pixelsPerPoint;
    final rect = w.contentRect;
    final shape = ui.RRect.fromRectAndRadius(
      rect,
      ui.Radius.circular(style.cornerRadiusPoints * s),
    );
    canvas.save();
    canvas.clipRRect(shape, doAntiAlias: true);
    canvas.drawRect(rect, ui.Paint()..color = _body);
    // The title bar, with the three buttons of the window.
    final bar = 30.0 * s;
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, rect.width, bar), ui.Paint()..color = _chrome);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, bar - 1, rect.width, 1),
      ui.Paint()..color = _soft,
    );
    for (final (i, color) in const [
      ui.Color(0xFFFF5F57),
      ui.Color(0xFFFEBC2E),
      ui.Color(0xFF28C840),
    ].indexed) {
      canvas.drawCircle(
        ui.Offset((14 + i * 20) * s, bar / 2),
        6 * s,
        ui.Paint()..color = w.active ? color : _soft,
      );
    }
    final title = w.title.isEmpty ? (style.chinese ? '无标题' : 'Untitled') : w.title;
    _text(
      title,
      ui.Offset(rect.width / 2, bar / 2),
      size: 13 * s,
      color: w.active ? _ink : _ink.withValues(alpha: 0.5),
      weight: ui.FontWeight.w600,
      center: true,
      maxWidth: rect.width - 160 * s,
    );
    // A sidebar and some lines of text, so that the window looks used.
    final side = rect.width * 0.26;
    canvas.drawRect(ui.Rect.fromLTWH(0, bar, side, rect.height - bar), ui.Paint()..color = _side);
    canvas.drawRect(
      ui.Rect.fromLTWH(side - 1, bar, 1, rect.height - bar),
      ui.Paint()..color = _soft,
    );
    final lines = style.chinese
        ? const ['今天要做的事', '把报告发给设计部', '周五前确认预算', '预订周六的会议室']
        : const [
            'Things to do today',
            'Send the report to design',
            'Confirm the budget',
            'Book the room',
          ];
    for (var i = 0; i < 5; i++) {
      final y = bar + (18 + i * 26) * s;
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(
          ui.Rect.fromLTWH(14 * s, y, (side - 28 * s) * (i.isEven ? 0.86 : 0.6), 10 * s),
          ui.Radius.circular(5 * s),
        ),
        ui.Paint()..color = _soft,
      );
    }
    for (final (i, line) in lines.indexed) {
      _text(
        line,
        ui.Offset(side + 24 * s, bar + (28 + i * 30) * s),
        size: (i == 0 ? 18 : 14) * s,
        color: _ink,
        weight: i == 0 ? ui.FontWeight.w700 : ui.FontWeight.w400,
        maxWidth: rect.width - side - 48 * s,
      );
    }
    for (var i = 0; i < 4; i++) {
      final y = bar + (160 + i * 22) * s;
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(
          ui.Rect.fromLTWH(
            side + 24 * s,
            y,
            (rect.width - side - 48 * s) * (0.9 - i * 0.14),
            9 * s,
          ),
          ui.Radius.circular(4.5 * s),
        ),
        ui.Paint()..color = _soft,
      );
    }
    canvas.restore();
    // A thin outline, as windows of the system have.
    canvas.drawRRect(
      shape.deflate(0.5),
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = style.dark ? const ui.Color(0x33FFFFFF) : const ui.Color(0x26000000),
    );
  }

  void popup(ui.Rect rect, double s) {
    final shape = ui.RRect.fromRectAndRadius(rect, ui.Radius.circular(8 * s));
    canvas.drawRRect(
      shape.shift(ui.Offset(0, 4 * s)),
      ui.Paint()
        ..color = const ui.Color(0x33000000)
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 6 * s),
    );
    canvas.drawRRect(
      shape,
      ui.Paint()..color = style.dark ? const ui.Color(0xFF38383C) : const ui.Color(0xFFF8F8F9),
    );
    canvas.drawRRect(
      shape.deflate(0.5),
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..color = style.dark ? const ui.Color(0x33FFFFFF) : const ui.Color(0x26000000),
    );
    final items = style.chinese
        ? const ['拷贝', '粘贴', '全选', '查询']
        : const ['Copy', 'Paste', 'Select All', 'Look Up'];
    final row = math.max(8 * s, (rect.height - 12 * s) / items.length);
    for (final (i, item) in items.indexed) {
      final top = rect.top + 6 * s + i * row;
      if (top + row > rect.bottom) break;
      if (i == 1) {
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromLTWH(rect.left + 5 * s, top, rect.width - 10 * s, row),
            ui.Radius.circular(5 * s),
          ),
          ui.Paint()..color = const ui.Color(0xFF0A64F0),
        );
      }
      _text(
        item,
        ui.Offset(rect.left + 16 * s, top + row / 2),
        size: math.min(13 * s, row * 0.62),
        color: i == 1 ? const ui.Color(0xFFFFFFFF) : _ink,
        maxWidth: rect.width - 24 * s,
        vertical: true,
      );
    }
  }

  /// Draws [text] with its left edge (or middle, with [center]) at [at], centred on
  /// that point vertically.
  void _text(
    String text,
    ui.Offset at, {
    required double size,
    required ui.Color color,
    ui.FontWeight weight = ui.FontWeight.w400,
    bool center = false,
    bool vertical = true,
    double maxWidth = 4000,
  }) {
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              maxLines: 1,
              ellipsis: '...',
              textAlign: center ? ui.TextAlign.center : ui.TextAlign.left,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontSize: size,
              fontWeight: weight,
              fontFamily: style.fontFamily,
            ),
          )
          ..addText(text);
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: math.max(1, maxWidth)));
    final dx = center ? at.dx - maxWidth / 2 : at.dx;
    final dy = vertical ? at.dy - paragraph.height / 2 : at.dy;
    canvas.drawParagraph(paragraph, ui.Offset(dx, dy));
    paragraph.dispose();
  }
}
