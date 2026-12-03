import 'dart:math' as math;
import 'dart:ui' as ui;

import 'mock_demo_desktop.dart';

/// Everything the fake desktop shows. The session mutates one instance and
/// asks [DesktopPainter] to draw it.
class DesktopScene {
  DesktopScene({required this.size, required this.displayIndex});

  ui.Size size;

  /// 0-based index of the display being drawn (picks the wallpaper).
  int displayIndex;
  DateTime now = DateTime.now();

  /// Seconds since the session started; drives the animations.
  double t = 0;
  ui.Offset mouse = ui.Offset.zero;
  final Set<String> buttons = {};
  double wheelX = 0;
  double wheelY = 0;
  bool wheelInPixels = true;
  final List<String> terminalLines = [];
  String typed = '';
  int keysDown = 0;
  String lastEvent = '-';

  /// Overlay text shown in the middle of the screen until [flashUntil].
  String? flash;
  double flashUntil = 0;

  /// State of the public demonstration desktop that input can change.
  final DemoDesktopState demo = DemoDesktopState();

  /// Whether the display is a matched window, which has no desktop around it.
  bool matched = false;
}

/// Window positions of the fake desktop, as fractions of the display size so
/// that every display shape looks proportional.
class DesktopLayout {
  DesktopLayout(this.size) {
    final w = size.width;
    final h = size.height;
    menuBar = ui.Rect.fromLTWH(0, 0, w, 32 * scale);
    terminal = ui.Rect.fromLTWH(w * 0.05, h * 0.11, w * 0.42, h * 0.43);
    inspector = ui.Rect.fromLTWH(w * 0.52, h * 0.11, w * 0.30, h * 0.27);
    playground = ui.Rect.fromLTWH(w * 0.52, h * 0.42, w * 0.36, h * 0.30);
    notes = ui.Rect.fromLTWH(w * 0.05, h * 0.58, w * 0.42, h * 0.26);
    dock = ui.Rect.fromCenter(
      center: ui.Offset(w / 2, h - 52 * scale),
      width: 640 * scale,
      height: 72 * scale,
    );
    terminalBody = ui.Rect.fromLTRB(
      terminal.left,
      terminal.top + titleBar,
      terminal.right,
      terminal.bottom,
    );
    notesInput = ui.Rect.fromLTRB(
      notes.left + 16 * scale,
      notes.top + titleBar + 8 * scale,
      notes.right - 16 * scale,
      notes.bottom - 16 * scale,
    );
  }

  final ui.Size size;
  late final ui.Rect menuBar;
  late final ui.Rect terminal;
  late final ui.Rect terminalBody;
  late final ui.Rect inspector;
  late final ui.Rect playground;
  late final ui.Rect notes;
  late final ui.Rect notesInput;
  late final ui.Rect dock;

  double get scale => size.height / 1080;
  double get titleBar => 40 * scale;

  /// True where the remote cursor would be an I-beam.
  bool isTextArea(ui.Offset p) => notesInput.contains(p) || terminalBody.contains(p);
}

/// Draws a [DesktopScene].
class DesktopPainter {
  DesktopPainter({this.deviceName, this.fontFamily, this.demo});

  final String? deviceName;
  final String? fontFamily;

  /// Draws the fictional desktop of the public demonstration instead.
  final DemoDesktop? demo;
  final Map<String, ui.Paragraph> _paragraphs = {};

  static const _white = ui.Color(0xFFFFFFFF);
  static const _ink = ui.Color(0xFF14171C);

  ui.Paragraph _text(
    String text, {
    required double size,
    required ui.Color color,
    ui.FontWeight weight = ui.FontWeight.w400,
    double maxWidth = 4000,
    bool mono = false,
  }) {
    final key =
        '$text|${size.toStringAsFixed(1)}|${color.toARGB32()}|${weight.value}|$maxWidth|$mono';
    final cached = _paragraphs[key];
    if (cached != null) return cached;
    if (_paragraphs.length > 400) _paragraphs.clear();
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(maxLines: 1, ellipsis: '...'))
      ..pushStyle(
        ui.TextStyle(
          color: color,
          fontSize: size,
          fontWeight: weight,
          fontFamily: fontFamily ?? (mono ? 'Menlo' : null),
          fontFamilyFallback: mono
              ? const ['Menlo', 'Consolas', 'Courier New', 'monospace']
              : const ['PingFang SC', 'Microsoft YaHei', 'sans-serif'],
        ),
      )
      ..addText(text);
    final p = builder.build()..layout(ui.ParagraphConstraints(width: maxWidth));
    return _paragraphs[key] = p;
  }

  void _label(
    ui.Canvas canvas,
    String text,
    ui.Offset at, {
    required double size,
    ui.Color color = _white,
    ui.FontWeight weight = ui.FontWeight.w400,
    double maxWidth = 4000,
    bool mono = false,
    bool alignRight = false,
  }) {
    final p = _text(text, size: size, color: color, weight: weight, maxWidth: maxWidth, mono: mono);
    final dx = alignRight ? at.dx - p.longestLine : at.dx;
    canvas.drawParagraph(p, ui.Offset(dx, at.dy));
  }

  /// Paints the whole scene.
  void paint(ui.Canvas canvas, DesktopScene s) {
    if (demo case final demo?) {
      demo.paint(canvas, s);
      return;
    }
    final layout = DesktopLayout(s.size);
    final k = layout.scale;
    final w = s.size.width;
    final h = s.size.height;

    _wallpaper(canvas, s, w, h);
    _menuBar(canvas, s, layout, k);
    _terminal(canvas, s, layout, k);
    _inspector(canvas, s, layout, k);
    _playground(canvas, s, layout, k);
    _notes(canvas, s, layout, k);
    _dock(canvas, layout, k);
    _frameMarks(canvas, s, w, h, k);
    _flash(canvas, s, w, h, k);
  }

  void _wallpaper(ui.Canvas canvas, DesktopScene s, double w, double h) {
    final colors = s.displayIndex == 0
        ? const [ui.Color(0xFF1B2A6B), ui.Color(0xFF5B3FC4), ui.Color(0xFFD9548A)]
        : const [ui.Color(0xFF0B3C49), ui.Color(0xFF1B7A6E), ui.Color(0xFF9BCB6B)];
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, w, h),
      ui.Paint()
        ..shader = ui.Gradient.linear(ui.Offset.zero, ui.Offset(w, h), colors, const [0, 0.55, 1]),
    );
    final glow = ui.Paint()
      ..shader = ui.Gradient.radial(
        ui.Offset(w * 0.78, h * 0.2),
        h * 0.55,
        const [ui.Color(0x33FFFFFF), ui.Color(0x00FFFFFF)],
      );
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, w, h), glow);
  }

  void _menuBar(ui.Canvas canvas, DesktopScene s, DesktopLayout l, double k) {
    canvas.drawRect(l.menuBar, ui.Paint()..color = const ui.Color(0x66000000));
    final y = 6 * k;
    _label(
      canvas,
      deviceName ?? 'KubeDesk Demo',
      ui.Offset(16 * k, y),
      size: 16 * k,
      weight: ui.FontWeight.w700,
      maxWidth: deviceName == null ? 4000 : 142 * k,
    );
    var x = 170 * k;
    for (final item in const ['File', 'Edit', 'View', 'Window', 'Help']) {
      _label(canvas, item, ui.Offset(x, y), size: 16 * k);
      x += (item.length * 9 + 30) * k;
    }
    final n = s.now;
    String two(int v) => v.toString().padLeft(2, '0');
    _label(
      canvas,
      '${two(n.hour)}:${two(n.minute)}:${two(n.second)}',
      ui.Offset(s.size.width - 16 * k, y),
      size: 16 * k,
      weight: ui.FontWeight.w600,
      alignRight: true,
    );
    _label(
      canvas,
      'Display ${s.displayIndex + 1}',
      ui.Offset(s.size.width - 120 * k, y),
      size: 16 * k,
      color: const ui.Color(0xCCFFFFFF),
      alignRight: true,
    );
  }

  void _window(
    ui.Canvas canvas,
    ui.Rect r,
    String title,
    double k, {
    ui.Color body = const ui.Color(0xFFF7F8FA),
  }) {
    for (var i = 3; i >= 1; i--) {
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(
          r.inflate(i * 4 * k).translate(0, 6 * k),
          ui.Radius.circular(14 * k),
        ),
        ui.Paint()..color = const ui.Color.fromARGB(14, 0, 0, 0),
      );
    }
    final rr = ui.RRect.fromRectAndRadius(r, ui.Radius.circular(12 * k));
    canvas.drawRRect(rr, ui.Paint()..color = body);
    final bar = ui.RRect.fromRectAndCorners(
      ui.Rect.fromLTWH(r.left, r.top, r.width, 40 * k),
      topLeft: ui.Radius.circular(12 * k),
      topRight: ui.Radius.circular(12 * k),
    );
    canvas.drawRRect(bar, ui.Paint()..color = const ui.Color(0xFFE3E6EC));
    const dots = [ui.Color(0xFFFF5F57), ui.Color(0xFFFEBC2E), ui.Color(0xFF28C840)];
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        ui.Offset(r.left + (18 + i * 22) * k, r.top + 20 * k),
        6 * k,
        ui.Paint()..color = dots[i],
      );
    }
    _label(
      canvas,
      title,
      ui.Offset(r.left + 96 * k, r.top + 10 * k),
      size: 16 * k,
      color: const ui.Color(0xFF3A4150),
      weight: ui.FontWeight.w600,
    );
  }

  void _terminal(ui.Canvas canvas, DesktopScene s, DesktopLayout l, double k) {
    _window(canvas, l.terminal, 'Terminal', k, body: const ui.Color(0xFF12161D));
    final body = l.terminalBody;
    final lineH = 22 * k;
    final maxLines = ((body.height - 56 * k) / lineH).floor();
    final lines = s.terminalLines.length > maxLines
        ? s.terminalLines.sublist(s.terminalLines.length - maxLines)
        : s.terminalLines;
    var y = body.top + 12 * k;
    for (final line in lines) {
      _label(
        canvas,
        line,
        ui.Offset(body.left + 16 * k, y),
        size: 15 * k,
        color: const ui.Color(0xFFA9B4C6),
        maxWidth: body.width - 32 * k,
        mono: true,
      );
      y += lineH;
    }
    final promptY = body.bottom - 36 * k;
    canvas.drawRect(
      ui.Rect.fromLTWH(body.left + 12 * k, promptY - 8 * k, body.width - 24 * k, 1),
      ui.Paint()..color = const ui.Color(0xFF2A3140),
    );
    final prompt = '\$ ${s.typed}';
    _label(
      canvas,
      prompt,
      ui.Offset(body.left + 16 * k, promptY),
      size: 16 * k,
      color: const ui.Color(0xFF7FE0A8),
      maxWidth: body.width - 60 * k,
      mono: true,
    );
    if ((s.t * 2).floor().isEven) {
      final p = _text(
        prompt,
        size: 16 * k,
        color: _white,
        maxWidth: body.width - 60 * k,
        mono: true,
      );
      final cx = body.left + 16 * k + p.longestLine + 2 * k;
      canvas.drawRect(
        ui.Rect.fromLTWH(cx, promptY + 1 * k, 9 * k, 19 * k),
        ui.Paint()..color = const ui.Color(0xFF7FE0A8),
      );
    }
  }

  void _inspector(ui.Canvas canvas, DesktopScene s, DesktopLayout l, double k) {
    _window(canvas, l.inspector, 'Inspector', k);
    final r = l.inspector;
    final rows = [
      'mouse   ${s.mouse.dx.round()}, ${s.mouse.dy.round()}',
      'buttons ${s.buttons.isEmpty ? '-' : (s.buttons.toList()..sort()).join(' + ')}',
      'wheel   ${s.wheelX.round()}, ${s.wheelY.round()} ${s.wheelInPixels ? 'px' : 'lines'}',
      'keys    ${s.keysDown} down',
      'last    ${s.lastEvent}',
      'screen  ${s.size.width.round()} x ${s.size.height.round()}',
    ];
    var y = r.top + 56 * k;
    for (final row in rows) {
      _label(
        canvas,
        row,
        ui.Offset(r.left + 20 * k, y),
        size: 16 * k,
        color: _ink,
        maxWidth: r.width - 40 * k,
        mono: true,
      );
      y += 28 * k;
    }
  }

  void _playground(ui.Canvas canvas, DesktopScene s, DesktopLayout l, double k) {
    _window(canvas, l.playground, 'Playground', k, body: const ui.Color(0xFFFFFFFF));
    final r = ui.Rect.fromLTRB(
      l.playground.left,
      l.playground.top + 40 * k,
      l.playground.right,
      l.playground.bottom,
    );
    canvas.save();
    canvas.clipRect(r);
    // Sine wave.
    final wave = ui.Path();
    final mid = r.top + r.height * 0.7;
    for (var i = 0; i <= 64; i++) {
      final x = r.left + r.width * i / 64;
      final y = mid + math.sin(i / 64 * math.pi * 4 + s.t * 3) * r.height * 0.1;
      if (i == 0) {
        wave.moveTo(x, y);
      } else {
        wave.lineTo(x, y);
      }
    }
    canvas.drawPath(
      wave,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 3 * k
        ..color = const ui.Color(0xFF5B6CFF),
    );
    // Bouncing ball.
    const period = 3.2;
    final phase = (s.t / period) % 1.0;
    final tri = phase < 0.5 ? phase * 2 : (1 - phase) * 2;
    final ballR = 22 * k;
    final bx = r.left + ballR + (r.width - 2 * ballR) * tri;
    final by = r.top + ballR + (r.height * 0.5 - ballR) * (1 - (math.sin(s.t * 4).abs()));
    canvas.drawCircle(ui.Offset(bx, by), ballR, ui.Paint()..color = const ui.Color(0xFFFF6B8B));
    canvas.drawCircle(
      ui.Offset(bx - ballR * 0.3, by - ballR * 0.3),
      ballR * 0.28,
      ui.Paint()..color = const ui.Color(0x66FFFFFF),
    );
    canvas.restore();
  }

  void _notes(ui.Canvas canvas, DesktopScene s, DesktopLayout l, double k) {
    _window(canvas, l.notes, 'Notes', k, body: const ui.Color(0xFFFFFBEA));
    final input = l.notesInput;
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(input, ui.Radius.circular(8 * k)),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(input, ui.Radius.circular(8 * k)),
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1.5 * k
        ..color = const ui.Color(0xFFD9C97A),
    );
    _label(
      canvas,
      'Text area: the cursor turns into an I-beam here.',
      ui.Offset(input.left + 14 * k, input.top + 14 * k),
      size: 16 * k,
      color: const ui.Color(0xFF6B7280),
      maxWidth: input.width - 28 * k,
    );
    final preview = s.typed.isEmpty ? '' : 'typed: ${s.typed}';
    _label(
      canvas,
      preview,
      ui.Offset(input.left + 14 * k, input.top + 46 * k),
      size: 18 * k,
      color: _ink,
      maxWidth: input.width - 28 * k,
    );
  }

  void _dock(ui.Canvas canvas, DesktopLayout l, double k) {
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(l.dock, ui.Radius.circular(22 * k)),
      ui.Paint()..color = const ui.Color(0x55FFFFFF),
    );
    const palette = [
      ui.Color(0xFF4F8CFF),
      ui.Color(0xFF34C77B),
      ui.Color(0xFFFFB02E),
      ui.Color(0xFFFF5C7A),
      ui.Color(0xFF8E7CFF),
      ui.Color(0xFF2CC4D8),
      ui.Color(0xFFF2F4F8),
      ui.Color(0xFF3A4150),
    ];
    final size = 52 * k;
    final gap = (l.dock.width - palette.length * size) / (palette.length + 1);
    for (var i = 0; i < palette.length; i++) {
      final left = l.dock.left + gap + i * (size + gap);
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(
          ui.Rect.fromLTWH(left, l.dock.top + (l.dock.height - size) / 2, size, size),
          ui.Radius.circular(13 * k),
        ),
        ui.Paint()..color = palette[i],
      );
    }
  }

  /// Border, corner brackets and the size label: they make cropping, scaling
  /// and aspect ratio mistakes of the viewer obvious.
  void _frameMarks(ui.Canvas canvas, DesktopScene s, double w, double h, double k) {
    final stroke = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3 * k
      ..color = const ui.Color(0xCCFFFFFF);
    canvas.drawRect(ui.Rect.fromLTWH(1.5 * k, 1.5 * k, w - 3 * k, h - 3 * k), stroke);
    final arm = 36 * k;
    final bracket = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 6 * k
      ..strokeCap = ui.StrokeCap.square
      ..color = const ui.Color(0xFFFFE066);
    final inset = 6 * k;
    for (final (cx, cy, dx, dy) in [
      (inset, inset, 1.0, 1.0),
      (w - inset, inset, -1.0, 1.0),
      (inset, h - inset, 1.0, -1.0),
      (w - inset, h - inset, -1.0, -1.0),
    ]) {
      canvas.drawLine(ui.Offset(cx, cy), ui.Offset(cx + dx * arm, cy), bracket);
      canvas.drawLine(ui.Offset(cx, cy), ui.Offset(cx, cy + dy * arm), bracket);
    }
    final label = '${w.round()} x ${h.round()}';
    final p = _text(label, size: 20 * k, color: _white, weight: ui.FontWeight.w700, mono: true);
    final box = ui.Rect.fromLTWH(
      w - p.longestLine - 44 * k,
      h - 54 * k,
      p.longestLine + 28 * k,
      34 * k,
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(box, ui.Radius.circular(8 * k)),
      ui.Paint()..color = const ui.Color(0xB3000000),
    );
    canvas.drawParagraph(p, ui.Offset(box.left + 14 * k, box.top + 5 * k));
  }

  void _flash(ui.Canvas canvas, DesktopScene s, double w, double h, double k) {
    final text = s.flash;
    if (text == null || s.t > s.flashUntil) return;
    final p = _text(text, size: 34 * k, color: _white, weight: ui.FontWeight.w700);
    final box = ui.Rect.fromCenter(
      center: ui.Offset(w / 2, h / 2),
      width: p.longestLine + 90 * k,
      height: 110 * k,
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(box, ui.Radius.circular(18 * k)),
      ui.Paint()..color = const ui.Color(0xE6101319),
    );
    canvas.drawParagraph(p, ui.Offset(box.left + 45 * k, box.top + 34 * k));
  }
}

/// Procedurally drawn cursor bitmaps.
abstract final class MockCursorShapes {
  /// Arrow; hotspot is its tip at (1, 1).
  static ui.Image arrow() {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    final path = ui.Path()
      ..moveTo(1, 1)
      ..lineTo(1, 18)
      ..lineTo(5.5, 14)
      ..lineTo(9, 22)
      ..lineTo(12, 20.6)
      ..lineTo(8.6, 12.8)
      ..lineTo(14.5, 12.8)
      ..close();
    c.drawPath(
      path,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = ui.StrokeJoin.round
        ..color = const ui.Color(0xFFFFFFFF),
    );
    c.drawPath(path, ui.Paint()..color = const ui.Color(0xFF000000));
    final pic = rec.endRecording();
    final image = pic.toImageSync(24, 28);
    pic.dispose();
    return image;
  }

  /// I-beam; hotspot is its centre at (8, 14).
  static ui.Image iBeam() {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    ui.Paint stroke(ui.Color color, double width) => ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = ui.StrokeCap.round
      ..color = color;
    for (final (color, width) in [
      (const ui.Color(0xFFFFFFFF), 4.0),
      (const ui.Color(0xFF000000), 1.6),
    ]) {
      final p = stroke(color, width);
      c.drawLine(const ui.Offset(8, 3), const ui.Offset(8, 25), p);
      c.drawLine(const ui.Offset(4, 3), const ui.Offset(12, 3), p);
      c.drawLine(const ui.Offset(4, 25), const ui.Offset(12, 25), p);
    }
    final pic = rec.endRecording();
    final image = pic.toImageSync(16, 28);
    pic.dispose();
    return image;
  }
}
