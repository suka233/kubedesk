import 'dart:math' as math;
import 'dart:ui' as ui;

import '../api/models.dart' show DevicePlatform;
import 'mock_demo.dart';
import 'mock_desktop.dart';

/// Which field of the fictional desktop receives typed text.
enum DemoFocus { none, search, chat }

/// What input can change on the fictional desktop.
class DemoDesktopState {
  DemoFocus focus = DemoFocus.none;
  int selectedFile = -1;
  final List<String> sent = [];
}

/// Where everything sits on one display of the fictional desktop. Fractions
/// of the display keep every shape of display proportional.
class DemoLayout {
  /// With [scale] the sizes do not follow the height of the display: a matched
  /// window keeps its content at the same pixel size however large it is.
  DemoLayout(this.size, this.platform, this.display, {double? scale}) {
    final w = size.width;
    final h = size.height;
    k = scale ?? h / 1080;
    final top = platform == DevicePlatform.windows ? 0.0 : 36 * k;
    final bottom = switch (platform) {
      DevicePlatform.windows => 64 * k,
      DevicePlatform.macos => 112 * k,
      _ => 0.0,
    };
    final left = platform == DevicePlatform.linux ? 96 * k : 0.0;
    work = ui.Rect.fromLTRB(left, top, w, h - bottom);
    ui.Rect part(double x, double y, double fw, double fh) => ui.Rect.fromLTWH(
      work.left + work.width * x,
      work.top + work.height * y,
      work.width * fw,
      work.height * fh,
    );
    design = part(0.03, 0.045, 0.57, 0.9);
    chat = part(0.63, 0.045, 0.34, 0.44);
    files = part(0.595, 0.515, 0.375, 0.44);
    sheet = part(0.03, 0.045, 0.64, 0.9);
    agenda = part(0.7, 0.045, 0.27, 0.4);
    notes = part(0.7, 0.475, 0.27, 0.43);
  }

  final ui.Size size;
  final DevicePlatform platform;
  final int display;
  late final double k;
  late final ui.Rect work;
  late final ui.Rect design;
  late final ui.Rect chat;
  late final ui.Rect files;
  late final ui.Rect sheet;
  late final ui.Rect agenda;
  late final ui.Rect notes;

  double get titleBar => 46 * k;

  ui.Rect body(ui.Rect window) =>
      ui.Rect.fromLTRB(window.left, window.top + titleBar, window.right, window.bottom);

  /// The search field in the toolbar of the folder window.
  ui.Rect get filesSearch {
    final b = body(files);
    return ui.Rect.fromLTWH(
      b.right - b.width * 0.42 - 16 * k,
      b.top + 10 * k,
      b.width * 0.42,
      38 * k,
    );
  }

  /// The grid cell of file number [index] in the folder window.
  ui.Rect fileTile(int index) {
    final b = body(files);
    final grid = ui.Rect.fromLTRB(
      b.left + 14 * k,
      b.top + 62 * k,
      b.right - 14 * k,
      b.bottom - 12 * k,
    );
    final cw = grid.width / 3;
    final ch = grid.height / 2;
    return ui.Rect.fromLTWH(
      grid.left + (index % 3) * cw,
      grid.top + (index ~/ 3) * ch,
      cw,
      ch,
    ).deflate(4 * k);
  }

  /// The message field of the chat window.
  ui.Rect get chatInput {
    final b = body(chat);
    return ui.Rect.fromLTRB(
      b.left + 14 * k,
      b.bottom - 58 * k,
      b.right - 14 * k,
      b.bottom - 14 * k,
    );
  }

  bool isTextArea(ui.Offset p) =>
      display == 0 && (filesSearch.contains(p) || chatInput.contains(p));
}

/// Draws a fictional, generic work desktop in the style of the peer's
/// operating system: a design file, a spreadsheet, a chat and a folder.
class DemoDesktop {
  DemoDesktop({required this.chinese, required this.platform, this.fontFamily});

  final bool chinese;
  final DevicePlatform platform;
  final String? fontFamily;
  final Map<String, ui.Paragraph> _paragraphs = {};

  bool get _mac => platform == DevicePlatform.macos;
  bool get _win => platform == DevicePlatform.windows;

  static const _ink = ui.Color(0xFF1F2430);
  static const _muted = ui.Color(0xFF6C7384);
  static const _faint = ui.Color(0xFFA3A9B8);
  static const _line = ui.Color(0xFFE3E6EE);
  static const _wash = ui.Color(0xFFF6F7FA);
  static const _white = ui.Color(0xFFFFFFFF);
  static const _violet = ui.Color(0xFF7B5CF5);
  static const _green = ui.Color(0xFF1FA971);
  static const _blue = ui.Color(0xFF3B82F6);
  static const _amber = ui.Color(0xFFF5A524);
  static const _rose = ui.Color(0xFFEF5B8A);

  String _t(String zh, String en) => chinese ? zh : en;

  String _name(MockDemoFile file) => chinese ? file.zh : file.en;

  // Text ---------------------------------------------------------------------

  ui.Paragraph _para(
    String text,
    double size,
    ui.Color color, {
    ui.FontWeight weight = ui.FontWeight.w400,
    double maxWidth = 4000,
    int maxLines = 1,
    ui.TextAlign align = ui.TextAlign.left,
  }) {
    final key =
        '$text|${size.toStringAsFixed(1)}|${color.toARGB32()}|${weight.value}|$maxWidth|$maxLines|${align.index}';
    final cached = _paragraphs[key];
    if (cached != null) return cached;
    if (_paragraphs.length > 600) _paragraphs.clear();
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(maxLines: maxLines, ellipsis: '…', textAlign: align, height: 1.25),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontSize: size,
              fontWeight: weight,
              fontFamily: fontFamily,
              fontFamilyFallback: const ['PingFang SC', 'Microsoft YaHei', 'sans-serif'],
            ),
          )
          ..addText(text);
    final paragraph = builder.build()..layout(ui.ParagraphConstraints(width: maxWidth));
    return _paragraphs[key] = paragraph;
  }

  /// Draws [text] with its top left at [at]; returns the width it took.
  double _text(
    ui.Canvas canvas,
    String text,
    ui.Offset at,
    double size, {
    ui.Color color = _ink,
    ui.FontWeight weight = ui.FontWeight.w400,
    double maxWidth = 4000,
    int maxLines = 1,
    ui.TextAlign align = ui.TextAlign.left,
  }) {
    final p = _para(
      text,
      size,
      color,
      weight: weight,
      maxWidth: maxWidth,
      maxLines: maxLines,
      align: align,
    );
    canvas.drawParagraph(p, at);
    return p.longestLine;
  }

  /// Draws a single line of text centred in [rect].
  void _centered(
    ui.Canvas canvas,
    String text,
    ui.Rect rect,
    double size, {
    ui.Color color = _ink,
    ui.FontWeight weight = ui.FontWeight.w400,
  }) {
    final p = _para(
      text,
      size,
      color,
      weight: weight,
      maxWidth: rect.width,
      align: ui.TextAlign.center,
    );
    canvas.drawParagraph(p, ui.Offset(rect.left, rect.center.dy - p.height / 2));
  }

  // Shapes -------------------------------------------------------------------

  void _fill(ui.Canvas canvas, ui.Rect rect, ui.Color color, [double radius = 0]) =>
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(rect, ui.Radius.circular(radius)),
        ui.Paint()..color = color,
      );

  void _stroke(ui.Canvas canvas, ui.Rect rect, ui.Color color, double width, [double radius = 0]) =>
      canvas.drawRRect(
        ui.RRect.fromRectAndRadius(rect, ui.Radius.circular(radius)),
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color,
      );

  void _shadow(
    ui.Canvas canvas,
    ui.Rect rect,
    double radius,
    double blur, {
    double dy = 0,
    int alpha = 60,
  }) => canvas.drawRRect(
    ui.RRect.fromRectAndRadius(rect.translate(0, dy), ui.Radius.circular(radius)),
    ui.Paint()
      ..color = ui.Color.fromARGB(alpha, 20, 24, 40)
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, blur / 2),
  );

  void _line2(ui.Canvas canvas, ui.Offset a, ui.Offset b, ui.Color color, double width) =>
      canvas.drawLine(
        a,
        b,
        ui.Paint()
          ..color = color
          ..strokeWidth = width
          ..strokeCap = ui.StrokeCap.round,
      );

  ui.Shader _gradient(ui.Rect r, ui.Color a, ui.Color b, {bool vertical = false}) =>
      ui.Gradient.linear(
        vertical ? r.topCenter : r.topLeft,
        vertical ? r.bottomCenter : r.bottomRight,
        [a, b],
      );

  /// A grey placeholder for a line of text.
  void _bar(ui.Canvas canvas, double x, double y, double w, double h, [ui.Color color = _line]) =>
      _fill(canvas, ui.Rect.fromLTWH(x, y, w, h), color, h / 2);

  // Entry point --------------------------------------------------------------

  /// Paints one display, or the matched window when [DesktopScene.matched].
  void paint(ui.Canvas canvas, DesktopScene s) {
    final l = DemoLayout(s.size, platform, s.displayIndex);
    final hover = s.mouse;
    if (s.matched) {
      _matched(canvas, s, DemoLayout(s.size, platform, s.displayIndex, scale: 0.78));
      return;
    }
    _wallpaper(canvas, s, l);
    if (s.displayIndex == 0) {
      _chat(canvas, s, l, hover);
      _design(canvas, s, l, l.design, hover, active: true);
      _files(canvas, s, l, hover);
    } else {
      _sheet(canvas, s, l, l.sheet, hover);
      _agenda(canvas, s, l);
      _notes(canvas, s, l);
    }
    switch (platform) {
      case DevicePlatform.windows:
        _taskbar(canvas, s, l);
      case DevicePlatform.linux:
        _linuxPanel(canvas, s, l);
      default:
        _menuBar(canvas, s, l);
        if (s.displayIndex == 0) _dock(canvas, l);
    }
  }

  /// One window filling the display, as the host shows a matched window.
  void _matched(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final r = ui.Offset.zero & s.size;
    _design(canvas, s, l, r, s.mouse, active: true, floating: false);
  }

  /// Full-bleed content of one application window, for a window workspace.
  void paintWindow(ui.Canvas canvas, ui.Size size, int kind, DesktopScene s) {
    final l = DemoLayout(size, platform, 0);
    final r = ui.Offset.zero & size;
    switch (kind) {
      case 1:
        _design(canvas, s, l, r, ui.Offset.zero, active: true, floating: false);
      case 2:
        _sheet(canvas, s, l, r, ui.Offset.zero, floating: false);
      case 3:
        _chat(canvas, s, l, ui.Offset.zero, bounds: r);
      default:
        _files(canvas, s, l, ui.Offset.zero, bounds: r);
    }
  }

  // Wallpaper and system chrome ----------------------------------------------

  void _wallpaper(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final w = s.size.width;
    final h = s.size.height;
    final colors = switch (platform) {
      DevicePlatform.windows => const [
        ui.Color(0xFF123C8C),
        ui.Color(0xFF2A74D6),
        ui.Color(0xFF8CC4F5),
      ],
      DevicePlatform.linux => const [
        ui.Color(0xFF0E3A44),
        ui.Color(0xFF1C7C77),
        ui.Color(0xFFA6DBA0),
      ],
      _ => const [ui.Color(0xFFD9CFF5), ui.Color(0xFFF1C6DA), ui.Color(0xFFFBE2C4)],
    };
    final mirrored = s.displayIndex == 1;
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, w, h),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          mirrored ? ui.Offset(w, 0) : ui.Offset.zero,
          mirrored ? ui.Offset(0, h) : ui.Offset(w, h),
          colors,
          const [0, 0.55, 1],
        ),
    );
    void orb(double x, double y, double r, ui.Color c) => canvas.drawCircle(
      ui.Offset(w * x, h * y),
      h * r,
      ui.Paint()
        ..color = c
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, h * r * 0.35),
    );
    final light = _mac;
    orb(0.82, 0.2, 0.34, light ? const ui.Color(0x66FFFFFF) : const ui.Color(0x33FFFFFF));
    orb(0.12, 0.92, 0.3, light ? const ui.Color(0x55B6A4F0) : const ui.Color(0x2AFFFFFF));
    if (_win) {
      final ribbon = ui.Path()
        ..moveTo(w * 0.35, h)
        ..cubicTo(w * 0.5, h * 0.6, w * 0.7, h * 0.95, w, h * 0.45)
        ..lineTo(w, h * 0.62)
        ..cubicTo(w * 0.75, h * 1.05, w * 0.55, h * 0.7, w * 0.5, h)
        ..close();
      canvas.drawPath(ribbon, ui.Paint()..color = const ui.Color(0x22FFFFFF));
    }
  }

  String _clockText(DateTime n) =>
      '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';

  String _dateText(DateTime n) {
    const zhDay = ['一', '二', '三', '四', '五', '六', '日'];
    const enDay = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const enMonth = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final day = n.weekday - 1;
    return chinese
        ? '${n.month}月${n.day}日 周${zhDay[day]}'
        : '${enDay[day]} ${enMonth[n.month - 1]} ${n.day}';
  }

  void _menuBar(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final k = l.k;
    final w = s.size.width;
    final bar = ui.Rect.fromLTWH(0, 0, w, 36 * k);
    _fill(canvas, bar, const ui.Color(0xB8FFFFFF));
    _line2(
      canvas,
      ui.Offset(0, bar.bottom),
      ui.Offset(w, bar.bottom),
      const ui.Color(0x22000000),
      1,
    );
    var x = 22 * k;
    final app = s.displayIndex == 0 ? _t('设计稿', 'Design') : _t('表格', 'Sheet');
    x += _text(canvas, app, ui.Offset(x, 6 * k), 21 * k, weight: ui.FontWeight.w700) + 30 * k;
    for (final item
        in chinese
            ? const ['文件', '编辑', '视图', '窗口', '帮助']
            : const ['File', 'Edit', 'View', 'Window', 'Help']) {
      x +=
          _text(canvas, item, ui.Offset(x, 6 * k), 21 * k, color: const ui.Color(0xFF3A4152)) +
          28 * k;
    }
    // Status glyphs and the clock.
    final now = s.now;
    final clock = '${_dateText(now)}  ${_clockText(now)}';
    final cw = _para(clock, 21 * k, _ink, weight: ui.FontWeight.w500).longestLine;
    _text(canvas, clock, ui.Offset(w - 22 * k - cw, 6 * k), 21 * k, weight: ui.FontWeight.w500);
    var gx = w - 22 * k - cw - 38 * k;
    // Battery.
    _stroke(
      canvas,
      ui.Rect.fromLTWH(gx - 30 * k, 11 * k, 30 * k, 15 * k),
      const ui.Color(0xFF3A4152),
      1.8 * k,
      4 * k,
    );
    _fill(
      canvas,
      ui.Rect.fromLTWH(gx - 27 * k, 14 * k, 20 * k, 9 * k),
      const ui.Color(0xFF3A4152),
      2 * k,
    );
    // Signal arcs.
    gx -= 58 * k;
    final arc = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2.2 * k
      ..strokeCap = ui.StrokeCap.round
      ..color = const ui.Color(0xFF3A4152);
    for (var i = 1; i <= 3; i++) {
      canvas.drawArc(
        ui.Rect.fromCircle(center: ui.Offset(gx, 27 * k), radius: i * 6 * k),
        -math.pi * 0.78,
        math.pi * 0.56,
        false,
        arc,
      );
    }
    canvas.drawCircle(ui.Offset(gx, 26 * k), 2 * k, ui.Paint()..color = const ui.Color(0xFF3A4152));
  }

  static const _appColors = [
    [ui.Color(0xFF7B5CF5), ui.Color(0xFFB59CFF)],
    [ui.Color(0xFF1FA971), ui.Color(0xFF7AE0B0)],
    [ui.Color(0xFF3B82F6), ui.Color(0xFF8DBBFF)],
    [ui.Color(0xFFF5A524), ui.Color(0xFFFFD27A)],
    [ui.Color(0xFFEF5B8A), ui.Color(0xFFFFA2BE)],
    [ui.Color(0xFF14B8C4), ui.Color(0xFF86E3EA)],
    [ui.Color(0xFF4B5563), ui.Color(0xFF9AA3B2)],
  ];

  /// A generic application icon: a coloured rounded square with a simple glyph.
  void _appIcon(ui.Canvas canvas, ui.Rect r, int index, double k) {
    final colors = _appColors[index % _appColors.length];
    _shadow(canvas, r, r.width * 0.26, 10 * k, dy: 3 * k, alpha: 40);
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(r, ui.Radius.circular(r.width * 0.26)),
      ui.Paint()..shader = _gradient(r, colors[1], colors[0], vertical: true),
    );
    final c = r.center;
    final u = r.width;
    final glyph = ui.Paint()
      ..color = const ui.Color(0xF2FFFFFF)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = u * 0.07
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    switch (index % 7) {
      case 0:
        canvas.drawCircle(c, u * 0.2, glyph);
        canvas.drawCircle(c, u * 0.04, ui.Paint()..color = const ui.Color(0xF2FFFFFF));
      case 1:
        for (var i = -1; i <= 1; i++) {
          _line2(
            canvas,
            ui.Offset(c.dx - u * 0.2, c.dy + i * u * 0.13),
            ui.Offset(c.dx + u * 0.2, c.dy + i * u * 0.13),
            const ui.Color(0xF2FFFFFF),
            u * 0.07,
          );
        }
      case 2:
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromCenter(center: c, width: u * 0.42, height: u * 0.32),
            ui.Radius.circular(u * 0.08),
          ),
          glyph,
        );
      case 3:
        canvas.drawPath(
          ui.Path()
            ..moveTo(c.dx - u * 0.12, c.dy - u * 0.18)
            ..lineTo(c.dx + u * 0.18, c.dy)
            ..lineTo(c.dx - u * 0.12, c.dy + u * 0.18)
            ..close(),
          glyph,
        );
      case 4:
        canvas.drawArc(ui.Rect.fromCircle(center: c, radius: u * 0.2), 0.4, 4.8, false, glyph);
      case 5:
        _line2(
          canvas,
          ui.Offset(c.dx - u * 0.18, c.dy + u * 0.12),
          ui.Offset(c.dx, c.dy - u * 0.16),
          const ui.Color(0xF2FFFFFF),
          u * 0.07,
        );
        _line2(
          canvas,
          ui.Offset(c.dx, c.dy - u * 0.16),
          ui.Offset(c.dx + u * 0.18, c.dy + u * 0.12),
          const ui.Color(0xF2FFFFFF),
          u * 0.07,
        );
      default:
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromCenter(center: c, width: u * 0.36, height: u * 0.36),
            ui.Radius.circular(u * 0.06),
          ),
          glyph,
        );
    }
  }

  void _dock(ui.Canvas canvas, DemoLayout l) {
    final k = l.k;
    final w = l.size.width;
    final h = l.size.height;
    const count = 7;
    final icon = 70 * k;
    final gap = 16 * k;
    final width = count * icon + (count + 1) * gap;
    final bar = ui.Rect.fromLTWH((w - width) / 2, h - 100 * k, width, icon + 2 * 12 * k);
    _shadow(canvas, bar, 28 * k, 26 * k, dy: 8 * k, alpha: 50);
    _fill(canvas, bar, const ui.Color(0x99FFFFFF), 28 * k);
    _stroke(canvas, bar, const ui.Color(0xAAFFFFFF), 1.5 * k, 28 * k);
    for (var i = 0; i < count; i++) {
      final r = ui.Rect.fromLTWH(bar.left + gap + i * (icon + gap), bar.top + 12 * k, icon, icon);
      _appIcon(canvas, r, i, k);
      if (i < 4) {
        canvas.drawCircle(
          ui.Offset(r.center.dx, bar.bottom - 5 * k),
          2.6 * k,
          ui.Paint()..color = const ui.Color(0xAA2A3040),
        );
      }
    }
  }

  void _taskbar(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final k = l.k;
    final w = s.size.width;
    final h = s.size.height;
    final bar = ui.Rect.fromLTWH(0, h - 64 * k, w, 64 * k);
    _fill(canvas, bar, const ui.Color(0xE6F2F4FA));
    _line2(canvas, bar.topLeft, bar.topRight, const ui.Color(0x33000000), 1);
    // Launcher: a ring with a dot, then the search pill.
    final y = bar.center.dy;
    final icon = 42 * k;
    final total = 6 * (icon + 12 * k);
    var x = w / 2 - total / 2;
    canvas.drawCircle(
      ui.Offset(x + icon / 2, y),
      icon * 0.34,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 4 * k
        ..color = const ui.Color(0xFF2A74D6),
    );
    canvas.drawCircle(
      ui.Offset(x + icon / 2, y),
      4.5 * k,
      ui.Paint()..color = const ui.Color(0xFF2A74D6),
    );
    x += icon + 12 * k;
    for (var i = 0; i < 5; i++) {
      _appIcon(canvas, ui.Rect.fromLTWH(x, y - icon / 2, icon, icon), i, k);
      if (i < 3) {
        _fill(
          canvas,
          ui.Rect.fromLTWH(x + icon * 0.3, bar.bottom - 8 * k, icon * 0.4, 4 * k),
          i == 0 ? const ui.Color(0xFF2A74D6) : const ui.Color(0xFF8A93A6),
          2 * k,
        );
      }
      x += icon + 12 * k;
    }
    // Tray and clock.
    final now = s.now;
    final time = _clockText(now);
    final date = chinese
        ? '${now.year}/${now.month}/${now.day}'
        : '${now.month}/${now.day}/${now.year}';
    final tw = _para(date, 17 * k, _ink).longestLine;
    _text(
      canvas,
      time,
      ui.Offset(
        w - 24 * k - tw / 2 - _para(time, 19 * k, _ink, weight: ui.FontWeight.w500).longestLine / 2,
        y - 24 * k,
      ),
      19 * k,
      weight: ui.FontWeight.w500,
    );
    _text(canvas, date, ui.Offset(w - 24 * k - tw, y + 1 * k), 17 * k, color: _muted);
    var gx = w - 24 * k - tw - 46 * k;
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        ui.Offset(gx - i * 36 * k, y),
        8 * k,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 2.4 * k
          ..color = const ui.Color(0xFF4A5266),
      );
    }
    // Search pill on the left.
    final pill = ui.Rect.fromLTWH(26 * k, y - 20 * k, 250 * k, 40 * k);
    _fill(canvas, pill, const ui.Color(0xFFFFFFFF), 20 * k);
    _stroke(canvas, pill, const ui.Color(0x22000000), 1, 20 * k);
    canvas.drawCircle(
      ui.Offset(pill.left + 24 * k, y - 1 * k),
      7 * k,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.4 * k
        ..color = _muted,
    );
    _text(
      canvas,
      _t('搜索', 'Search'),
      ui.Offset(pill.left + 46 * k, y - 14 * k),
      20 * k,
      color: _muted,
    );
  }

  void _linuxPanel(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final k = l.k;
    final w = s.size.width;
    final bar = ui.Rect.fromLTWH(0, 0, w, 36 * k);
    _fill(canvas, bar, const ui.Color(0xEB161C28));
    for (var i = 0; i < 4; i++) {
      canvas.drawCircle(
        ui.Offset(26 * k + i * 26 * k, 18 * k),
        6 * k,
        ui.Paint()..color = i == 0 ? const ui.Color(0xFFFFFFFF) : const ui.Color(0x66FFFFFF),
      );
    }
    final clock = '${_dateText(s.now)}  ${_clockText(s.now)}';
    final cw = _para(clock, 21 * k, _white, weight: ui.FontWeight.w500).longestLine;
    _text(
      canvas,
      clock,
      ui.Offset((w - cw) / 2, 6 * k),
      21 * k,
      color: _white,
      weight: ui.FontWeight.w500,
    );
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        ui.Offset(w - 30 * k - i * 34 * k, 18 * k),
        8 * k,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 2.2 * k
          ..color = const ui.Color(0xCCFFFFFF),
      );
    }
    // A slim dock down the left side.
    final dock = ui.Rect.fromLTWH(14 * k, 70 * k, 72 * k, s.size.height - 92 * k);
    _fill(canvas, dock, const ui.Color(0xB3161C28), 24 * k);
    final icon = 52 * k;
    for (var i = 0; i < 7; i++) {
      final y = dock.top + 20 * k + i * (icon + 22 * k);
      if (y + icon > dock.bottom - 12 * k) break;
      _appIcon(canvas, ui.Rect.fromLTWH(dock.left + 10 * k, y, icon, icon), i, k);
    }
  }

  // Windows ------------------------------------------------------------------

  /// Draws the frame of a window in the style of the operating system and
  /// returns the area below its title bar.
  ui.Rect _frame(
    ui.Canvas canvas,
    DemoLayout l,
    ui.Rect r,
    String title, {
    bool active = false,
    bool floating = true,
    ui.Color bar = const ui.Color(0xFFF1F2F6),
  }) {
    final k = l.k;
    final radius = floating ? (_win ? 10 * k : 16 * k) : 0.0;
    if (floating) {
      _shadow(canvas, r, radius, (active ? 60 : 36) * k, dy: 14 * k, alpha: active ? 90 : 60);
    }
    canvas.save();
    if (floating) canvas.clipRRect(ui.RRect.fromRectAndRadius(r, ui.Radius.circular(radius)));
    _fill(canvas, r, _white);
    final tb = ui.Rect.fromLTWH(r.left, r.top, r.width, l.titleBar);
    _fill(canvas, tb, bar);
    _line2(canvas, tb.bottomLeft, tb.bottomRight, _line, 1);
    final cy = tb.center.dy;
    final titleColor = active ? _ink : _muted;
    if (_mac) {
      const dots = [ui.Color(0xFFFF7A70), ui.Color(0xFFFFC857), ui.Color(0xFF5ED38A)];
      for (var i = 0; i < 3; i++) {
        canvas.drawCircle(
          ui.Offset(r.left + (24 + i * 28) * k, cy),
          8 * k,
          ui.Paint()..color = active ? dots[i] : const ui.Color(0xFFCDD1DB),
        );
      }
      final p = _para(
        title,
        21 * k,
        titleColor,
        weight: ui.FontWeight.w600,
        maxWidth: r.width - 220 * k,
      );
      canvas.drawParagraph(p, ui.Offset(r.center.dx - p.longestLine / 2, cy - p.height / 2));
    } else {
      _text(
        canvas,
        title,
        ui.Offset(r.left + 20 * k, cy - 14 * k),
        21 * k,
        color: titleColor,
        weight: ui.FontWeight.w600,
        maxWidth: r.width - 200 * k,
      );
      final glyph = ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.2 * k
        ..strokeCap = ui.StrokeCap.round
        ..color = _muted;
      final gx = r.right - 30 * k;
      if (_win) {
        canvas.drawLine(
          ui.Offset(gx - 5 * k, cy - 5 * k),
          ui.Offset(gx + 5 * k, cy + 5 * k),
          glyph,
        );
        canvas.drawLine(
          ui.Offset(gx + 5 * k, cy - 5 * k),
          ui.Offset(gx - 5 * k, cy + 5 * k),
          glyph,
        );
        canvas.drawRect(
          ui.Rect.fromCenter(center: ui.Offset(gx - 50 * k, cy), width: 11 * k, height: 11 * k),
          glyph,
        );
        canvas.drawLine(ui.Offset(gx - 105 * k, cy), ui.Offset(gx - 94 * k, cy), glyph);
      } else {
        for (var i = 0; i < 3; i++) {
          canvas.drawCircle(
            ui.Offset(gx - i * 34 * k, cy),
            12 * k,
            ui.Paint()..color = i == 0 ? const ui.Color(0xFFE5E8EF) : const ui.Color(0xFFEDEFF4),
          );
        }
        canvas.drawLine(
          ui.Offset(gx - 4 * k, cy - 4 * k),
          ui.Offset(gx + 4 * k, cy + 4 * k),
          glyph,
        );
        canvas.drawLine(
          ui.Offset(gx + 4 * k, cy - 4 * k),
          ui.Offset(gx - 4 * k, cy + 4 * k),
          glyph,
        );
      }
    }
    canvas.restore();
    if (floating) _stroke(canvas, r, const ui.Color(0x22000000), 1.2 * k, radius);
    return ui.Rect.fromLTRB(r.left, r.top + l.titleBar, r.right, r.bottom);
  }

  // Design file ---------------------------------------------------------------

  void _design(
    ui.Canvas canvas,
    DesktopScene s,
    DemoLayout l,
    ui.Rect window,
    ui.Offset hover, {
    bool active = false,
    bool floating = true,
  }) {
    final k = l.k;
    final b = _frame(
      canvas,
      l,
      window,
      _t('秋季发布会 · 设计稿', 'Autumn launch · Design'),
      active: active,
      floating: floating,
    );
    canvas.save();
    canvas.clipRect(b);
    // Toolbar.
    final tool = ui.Rect.fromLTWH(b.left, b.top, b.width, 58 * k);
    _fill(canvas, tool, _white);
    _line2(canvas, tool.bottomLeft, tool.bottomRight, _line, 1);
    for (var i = 0; i < 5; i++) {
      final cell = ui.Rect.fromLTWH(
        b.left + 16 * k + i * 46 * k,
        tool.top + 10 * k,
        38 * k,
        38 * k,
      );
      if (i == 0) _fill(canvas, cell, const ui.Color(0xFFEFE9FF), 9 * k);
      final c = cell.center;
      final glyph = ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.4 * k
        ..strokeJoin = ui.StrokeJoin.round
        ..strokeCap = ui.StrokeCap.round
        ..color = i == 0 ? _violet : _muted;
      switch (i) {
        case 0:
          canvas.drawPath(
            ui.Path()
              ..moveTo(c.dx - 6 * k, c.dy - 8 * k)
              ..lineTo(c.dx - 6 * k, c.dy + 8 * k)
              ..lineTo(c.dx - 1 * k, c.dy + 4 * k)
              ..lineTo(c.dx + 3 * k, c.dy + 10 * k)
              ..lineTo(c.dx + 6 * k, c.dy + 8 * k)
              ..lineTo(c.dx + 2 * k, c.dy + 2 * k)
              ..lineTo(c.dx + 8 * k, c.dy + 1 * k)
              ..close(),
            glyph,
          );
        case 1:
          canvas.drawRect(ui.Rect.fromCenter(center: c, width: 18 * k, height: 18 * k), glyph);
        case 2:
          canvas.drawCircle(c, 9 * k, glyph);
        case 3:
          _line2(
            canvas,
            ui.Offset(c.dx - 8 * k, c.dy - 8 * k),
            ui.Offset(c.dx + 8 * k, c.dy - 8 * k),
            glyph.color,
            2.4 * k,
          );
          _line2(
            canvas,
            ui.Offset(c.dx, c.dy - 8 * k),
            ui.Offset(c.dx, c.dy + 9 * k),
            glyph.color,
            2.4 * k,
          );
        default:
          canvas.drawArc(ui.Rect.fromCircle(center: c, radius: 9 * k), 0.5, 4.5, false, glyph);
      }
    }
    // Share button and zoom.
    final share = ui.Rect.fromLTWH(b.right - 124 * k, tool.top + 10 * k, 108 * k, 38 * k);
    _fill(canvas, share, _violet, 10 * k);
    _centered(canvas, _t('分享', 'Share'), share, 20 * k, color: _white, weight: ui.FontWeight.w600);
    final zoom = ui.Rect.fromLTWH(share.left - 98 * k, tool.top + 10 * k, 84 * k, 38 * k);
    _fill(canvas, zoom, _wash, 10 * k);
    _centered(canvas, '100%', zoom, 19 * k, color: _muted, weight: ui.FontWeight.w500);

    final below = ui.Rect.fromLTRB(b.left, tool.bottom, b.right, b.bottom);
    var canvasArea = below;
    if (below.width > 760 * k) {
      final layers = ui.Rect.fromLTWH(
        below.left,
        below.top,
        math.max(210 * k, below.width * 0.19),
        below.height,
      );
      _layers(canvas, layers, k);
      canvasArea = ui.Rect.fromLTRB(layers.right, below.top, below.right, below.bottom);
    }
    if (below.width > 1150 * k) {
      final props = ui.Rect.fromLTWH(
        below.right - math.max(230 * k, below.width * 0.2),
        below.top,
        math.max(230 * k, below.width * 0.2),
        below.height,
      );
      _properties(canvas, props, k);
      canvasArea = ui.Rect.fromLTRB(canvasArea.left, canvasArea.top, props.left, canvasArea.bottom);
    }
    _artboards(canvas, canvasArea, k);
    canvas.restore();
  }

  void _layers(ui.Canvas canvas, ui.Rect r, double k) {
    _fill(canvas, r, _wash);
    _line2(canvas, r.topRight, r.bottomRight, _line, 1);
    _text(
      canvas,
      _t('图层', 'Layers'),
      ui.Offset(r.left + 20 * k, r.top + 16 * k),
      18 * k,
      color: _faint,
      weight: ui.FontWeight.w600,
    );
    final names = chinese
        ? const ['封面', '标题', '主视觉', '按钮', '背景']
        : const ['Cover', 'Title', 'Key visual', 'Button', 'Background'];
    for (var i = 0; i < names.length; i++) {
      final row = ui.Rect.fromLTWH(
        r.left + 10 * k,
        r.top + 50 * k + i * 46 * k,
        r.width - 20 * k,
        40 * k,
      );
      if (i == 2) _fill(canvas, row, const ui.Color(0xFFE8E1FF), 9 * k);
      final c = [_violet, _ink, _rose, _blue, _faint][i];
      _fill(
        canvas,
        ui.Rect.fromLTWH(row.left + 12 * k, row.center.dy - 8 * k, 16 * k, 16 * k),
        c,
        4 * k,
      );
      _text(
        canvas,
        names[i],
        ui.Offset(row.left + 40 * k, row.center.dy - 13 * k),
        20 * k,
        color: i == 2 ? _violet : _ink,
        weight: i == 2 ? ui.FontWeight.w600 : ui.FontWeight.w400,
        maxWidth: row.width - 50 * k,
      );
    }
  }

  void _properties(ui.Canvas canvas, ui.Rect r, double k) {
    _fill(canvas, r, _wash);
    _line2(canvas, r.topLeft, r.bottomLeft, _line, 1);
    _text(
      canvas,
      _t('属性', 'Properties'),
      ui.Offset(r.left + 20 * k, r.top + 16 * k),
      18 * k,
      color: _faint,
      weight: ui.FontWeight.w600,
    );
    final rows = [
      (_t('位置', 'Position'), 'X 120   Y 80'),
      (_t('尺寸', 'Size'), 'W 560   H 220'),
      (_t('圆角', 'Radius'), '24'),
    ];
    for (var i = 0; i < rows.length; i++) {
      final y = r.top + 52 * k + i * 70 * k;
      _text(canvas, rows[i].$1, ui.Offset(r.left + 20 * k, y), 18 * k, color: _muted);
      final field = ui.Rect.fromLTWH(r.left + 20 * k, y + 26 * k, r.width - 40 * k, 34 * k);
      _fill(canvas, field, _white, 8 * k);
      _stroke(canvas, field, _line, 1.2 * k, 8 * k);
      _text(
        canvas,
        rows[i].$2,
        ui.Offset(field.left + 12 * k, field.top + 4 * k),
        19 * k,
        maxWidth: field.width - 20 * k,
      );
    }
    final y = r.top + 52 * k + rows.length * 70 * k;
    _text(canvas, _t('填充', 'Fill'), ui.Offset(r.left + 20 * k, y), 18 * k, color: _muted);
    const swatches = [_violet, _rose, _blue, _amber, _green];
    for (var i = 0; i < swatches.length; i++) {
      final cell = ui.Rect.fromLTWH(r.left + 20 * k + i * 42 * k, y + 28 * k, 32 * k, 32 * k);
      _fill(canvas, cell, swatches[i], 16 * k);
      if (i == 1) _stroke(canvas, cell.inflate(3 * k), _ink, 2 * k, 20 * k);
    }
  }

  void _artboards(ui.Canvas canvas, ui.Rect area, double k) {
    _fill(canvas, area, const ui.Color(0xFFECEEF4));
    final dots = ui.Paint()..color = const ui.Color(0xFFD6DAE5);
    for (var x = area.left + 22 * k; x < area.right; x += 28 * k) {
      for (var y = area.top + 22 * k; y < area.bottom; y += 28 * k) {
        canvas.drawCircle(ui.Offset(x, y), 1.3 * k, dots);
      }
    }
    // A narrow, tall area (a window on a phone) shows the mobile layout.
    final portrait = area.height > area.width * 1.1;
    final fit = portrait
        ? math.min(area.height * 0.86, area.width * 0.88 / 0.62)
        : math.min(area.width * 0.78 / 1.45, area.height * 0.8);
    final bw = portrait ? fit * 0.62 : fit * 1.45;
    final board = ui.Rect.fromCenter(
      center: portrait
          ? area.center.translate(0, 14 * k)
          : area.center.translate(-area.width * 0.04, 10 * k),
      width: bw,
      height: fit,
    );
    _text(
      canvas,
      portrait ? _t('首页 · 390', 'Home · 390') : _t('首页 · 1440', 'Home · 1440'),
      ui.Offset(board.left, board.top - 30 * k),
      18 * k,
      color: _muted,
      weight: ui.FontWeight.w500,
    );
    _shadow(canvas, board, 6 * k, 26 * k, dy: 8 * k, alpha: 45);
    _fill(canvas, board, _white, 6 * k);
    // Hero banner.
    final banner = ui.Rect.fromLTWH(
      board.left + board.width * 0.05,
      board.top + board.height * (portrait ? 0.05 : 0.07),
      board.width * 0.9,
      board.height * (portrait ? 0.3 : 0.4),
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(banner, ui.Radius.circular(18 * k)),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          banner.topLeft,
          banner.bottomRight,
          const [ui.Color(0xFF7B5CF5), ui.Color(0xFFEF5B8A), ui.Color(0xFFF5A524)],
          const [0, 0.65, 1],
        ),
    );
    canvas.drawCircle(
      banner.center.translate(banner.width * 0.28, -banner.height * 0.1),
      banner.height * 0.36,
      ui.Paint()..color = const ui.Color(0x33FFFFFF),
    );
    canvas.drawCircle(
      banner.center.translate(banner.width * 0.12, banner.height * 0.2),
      banner.height * 0.2,
      ui.Paint()..color = const ui.Color(0x26FFFFFF),
    );
    _text(
      canvas,
      _t('秋季新品发布', 'Autumn launch'),
      ui.Offset(banner.left + banner.width * 0.07, banner.top + banner.height * 0.22),
      portrait
          ? math.min(banner.height * 0.2, banner.width * 0.095)
          : math.max(22 * k, banner.height * 0.2),
      color: _white,
      weight: ui.FontWeight.w700,
      maxWidth: banner.width * (portrait ? 0.86 : 0.6),
    );
    _bar(
      canvas,
      banner.left + banner.width * 0.07,
      banner.top + banner.height * 0.58,
      banner.width * 0.36,
      9 * k,
      const ui.Color(0x88FFFFFF),
    );
    _bar(
      canvas,
      banner.left + banner.width * 0.07,
      banner.top + banner.height * 0.7,
      banner.width * 0.26,
      9 * k,
      const ui.Color(0x66FFFFFF),
    );
    // Selection box with handles around the banner.
    _stroke(canvas, banner.inflate(5 * k), _blue, 2.2 * k);
    for (final corner in [banner.topLeft, banner.topRight, banner.bottomLeft, banner.bottomRight]) {
      final hr = ui.Rect.fromCenter(
        center:
            corner +
            ui.Offset(
              corner.dx > banner.center.dx ? 5 * k : -5 * k,
              corner.dy > banner.center.dy ? 5 * k : -5 * k,
            ),
        width: 11 * k,
        height: 11 * k,
      );
      _fill(canvas, hr, _white, 2 * k);
      _stroke(canvas, hr, _blue, 2 * k, 2 * k);
    }
    final chip = ui.Rect.fromLTWH(
      banner.center.dx - 62 * k,
      banner.bottom + 14 * k,
      124 * k,
      30 * k,
    );
    _fill(canvas, chip, _blue, 8 * k);
    _centered(
      canvas,
      portrait ? '340 × 180' : '560 × 220',
      chip,
      17 * k,
      color: _white,
      weight: ui.FontWeight.w600,
    );
    // Cards below.
    const tints = [ui.Color(0xFFEFE9FF), ui.Color(0xFFFFE8EF), ui.Color(0xFFE6F0FF)];
    if (portrait) {
      final cards = ui.Rect.fromLTRB(
        banner.left,
        chip.bottom + 22 * k,
        banner.right,
        board.bottom - board.height * 0.05,
      );
      final gap = 12 * k;
      final rowHeight = (cards.height - 2 * gap) / 3;
      for (var i = 0; i < 3; i++) {
        final card = ui.Rect.fromLTWH(
          cards.left,
          cards.top + i * (rowHeight + gap),
          cards.width,
          rowHeight,
        );
        _fill(canvas, card, tints[i], 12 * k);
        canvas.drawCircle(
          ui.Offset(card.left + rowHeight * 0.5, card.center.dy),
          rowHeight * 0.22,
          ui.Paint()..color = [_violet, _rose, _blue][i],
        );
        _bar(
          canvas,
          card.left + rowHeight,
          card.center.dy - rowHeight * 0.16,
          card.width * 0.5,
          9 * k,
          const ui.Color(0xFFD5D9E6),
        );
        _bar(
          canvas,
          card.left + rowHeight,
          card.center.dy + rowHeight * 0.1,
          card.width * 0.32,
          9 * k,
          const ui.Color(0xFFD5D9E6),
        );
      }
      return;
    }
    final cards = ui.Rect.fromLTWH(
      banner.left,
      banner.bottom + 60 * k,
      banner.width,
      board.bottom - banner.bottom - 90 * k,
    );
    final cw = (cards.width - 2 * 14 * k) / 3;
    for (var i = 0; i < 3; i++) {
      final card = ui.Rect.fromLTWH(
        cards.left + i * (cw + 14 * k),
        cards.top,
        cw,
        math.max(10 * k, cards.height),
      );
      _fill(canvas, card, tints[i], 10 * k);
      canvas.drawCircle(
        card.topLeft + ui.Offset(22 * k, 24 * k),
        9 * k,
        ui.Paint()..color = [_violet, _rose, _blue][i],
      );
      _bar(
        canvas,
        card.left + 14 * k,
        card.top + card.height * 0.5,
        cw * 0.62,
        8 * k,
        const ui.Color(0xFFD5D9E6),
      );
      _bar(
        canvas,
        card.left + 14 * k,
        card.top + card.height * 0.7,
        cw * 0.42,
        8 * k,
        const ui.Color(0xFFD5D9E6),
      );
    }
    // A second artboard peeks in from the right.
    final peek = ui.Rect.fromLTWH(
      board.right + 36 * k,
      board.top,
      math.max(0, area.right - board.right - 36 * k),
      board.height,
    );
    if (peek.width > 40 * k) {
      _fill(canvas, peek, _white, 6 * k);
      _fill(
        canvas,
        ui.Rect.fromLTWH(peek.left + 20 * k, peek.top + 24 * k, peek.width - 20 * k, 90 * k),
        const ui.Color(0xFFE6F0FF),
        12 * k,
      );
    }
  }

  // Spreadsheet --------------------------------------------------------------

  void _sheet(
    ui.Canvas canvas,
    DesktopScene s,
    DemoLayout l,
    ui.Rect window,
    ui.Offset hover, {
    bool floating = true,
  }) {
    final k = l.k;
    final b = _frame(canvas, l, window, _t('季度销售汇总', 'Quarterly sales'), floating: floating);
    canvas.save();
    canvas.clipRect(b);
    // Formula bar.
    final bar = ui.Rect.fromLTWH(b.left, b.top, b.width, 54 * k);
    _line2(canvas, bar.bottomLeft, bar.bottomRight, _line, 1);
    final name = ui.Rect.fromLTWH(b.left + 14 * k, bar.top + 9 * k, 84 * k, 36 * k);
    _fill(canvas, name, _wash, 8 * k);
    _centered(canvas, 'C4', name, 19 * k, color: _muted, weight: ui.FontWeight.w600);
    _text(
      canvas,
      'fx',
      ui.Offset(name.right + 18 * k, bar.top + 12 * k),
      20 * k,
      color: _green,
      weight: ui.FontWeight.w700,
    );
    _text(
      canvas,
      '112,800',
      ui.Offset(name.right + 62 * k, bar.top + 12 * k),
      20 * k,
      color: _muted,
    );

    final showChart = b.width > 900 * k;
    final gridWidth = showChart ? b.width * 0.64 : b.width;
    final grid = ui.Rect.fromLTWH(b.left, bar.bottom, gridWidth, b.bottom - bar.bottom);
    final headers = chinese
        ? const ['月份', '华东', '华南', '华北', '合计']
        : const ['Month', 'East', 'South', 'North', 'Total'];
    final rows = chinese
        ? const ['7月', '8月', '9月', '10月', '11月']
        : const ['Jul', 'Aug', 'Sep', 'Oct', 'Nov'];
    const data = [
      [128400, 96200, 74800],
      [136900, 101500, 80300],
      [149200, 112800, 86900],
      [158700, 121400, 93600],
      [171300, 134900, 101200],
    ];
    final rowH = 48 * k;
    final indexW = 56 * k;
    final colW = (grid.width - indexW) / 5;
    // Column letters row.
    _fill(canvas, ui.Rect.fromLTWH(grid.left, grid.top, grid.width, rowH * 0.8), _wash);
    for (var c = 0; c < 5; c++) {
      _centered(
        canvas,
        String.fromCharCode(65 + c),
        ui.Rect.fromLTWH(grid.left + indexW + c * colW, grid.top, colW, rowH * 0.8),
        17 * k,
        color: _faint,
        weight: ui.FontWeight.w600,
      );
    }
    final top = grid.top + rowH * 0.8;
    final count = ((grid.bottom - top) / rowH).floor();
    for (var r = 0; r < count; r++) {
      final y = top + r * rowH;
      final cell = ui.Rect.fromLTWH(grid.left, y, grid.width, rowH);
      if (r == 0) _fill(canvas, cell, const ui.Color(0xFFE9F7F0));
      _fill(canvas, ui.Rect.fromLTWH(grid.left, y, indexW, rowH), _wash);
      _centered(
        canvas,
        '${r + 1}',
        ui.Rect.fromLTWH(grid.left, y, indexW, rowH),
        17 * k,
        color: _faint,
      );
      _line2(canvas, ui.Offset(grid.left, y + rowH), ui.Offset(grid.right, y + rowH), _line, 1);
      if (r > rows.length) continue;
      for (var c = 0; c < 5; c++) {
        final box = ui.Rect.fromLTWH(grid.left + indexW + c * colW, y, colW, rowH);
        final String text;
        var weight = ui.FontWeight.w400;
        if (r == 0) {
          text = headers[c];
          weight = ui.FontWeight.w700;
        } else if (c == 0) {
          text = rows[r - 1];
        } else if (c == 4) {
          text = _grouped(data[r - 1].fold<int>(0, (a, b) => a + b));
          weight = ui.FontWeight.w600;
        } else {
          text = _grouped(data[r - 1][c - 1]);
        }
        canvas.drawParagraph(
          _para(
            text,
            20 * k,
            _ink,
            weight: weight,
            maxWidth: colW - 24 * k,
            align: c == 0 ? ui.TextAlign.left : ui.TextAlign.right,
          ),
          ui.Offset(box.left + 12 * k, y + (rowH - 25 * k) / 2),
        );
      }
    }
    for (var c = 0; c <= 5; c++) {
      final x = grid.left + indexW + c * colW;
      _line2(
        canvas,
        ui.Offset(x, grid.top),
        ui.Offset(x, math.min(grid.bottom, top + count * rowH)),
        _line,
        1,
      );
    }
    // Selected cell C4.
    if (count > 3) {
      _stroke(
        canvas,
        ui.Rect.fromLTWH(grid.left + indexW + 2 * colW, top + 3 * rowH, colW, rowH),
        _green,
        3 * k,
      );
    }
    if (showChart) {
      final side = ui.Rect.fromLTRB(
        grid.right + 18 * k,
        bar.bottom + 18 * k,
        b.right - 18 * k,
        b.bottom - 18 * k,
      );
      final chart = ui.Rect.fromLTWH(
        side.left,
        side.top,
        side.width,
        math.min(side.height - 110 * k, 420 * k),
      );
      _chart(canvas, chart, k, data);
      _kpi(
        canvas,
        ui.Rect.fromLTRB(
          side.left,
          chart.bottom + 16 * k,
          side.right,
          math.min(side.bottom, chart.bottom + 16 * k + 96 * k),
        ),
        k,
      );
    }
    canvas.restore();
  }

  String _grouped(int value) {
    final text = value.toString();
    final out = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      if (i > 0 && (text.length - i) % 3 == 0) out.write(',');
      out.write(text[i]);
    }
    return out.toString();
  }

  void _kpi(ui.Canvas canvas, ui.Rect r, double k) {
    if (r.height < 70 * k || r.width < 160 * k) return;
    _fill(canvas, r, const ui.Color(0xFFE9F7F0), 14 * k);
    _text(
      canvas,
      _t('11月合计', 'November total'),
      ui.Offset(r.left + 20 * k, r.top + 12 * k),
      18 * k,
      color: _muted,
    );
    _text(
      canvas,
      '407,400',
      ui.Offset(r.left + 20 * k, r.top + 38 * k),
      32 * k,
      color: _green,
      weight: ui.FontWeight.w700,
      maxWidth: r.width * 0.6,
    );
    _text(
      canvas,
      '+9.0%',
      ui.Offset(
        r.right - 20 * k - _para('+9.0%', 22 * k, _green, weight: ui.FontWeight.w600).longestLine,
        r.top + 44 * k,
      ),
      22 * k,
      color: _green,
      weight: ui.FontWeight.w600,
    );
  }

  void _chart(ui.Canvas canvas, ui.Rect r, double k, List<List<int>> data) {
    if (r.width < 160 * k) return;
    _fill(canvas, r, _white, 14 * k);
    _stroke(canvas, r, _line, 1.2 * k, 14 * k);
    _text(
      canvas,
      _t('月度合计', 'Monthly total'),
      ui.Offset(r.left + 20 * k, r.top + 16 * k),
      20 * k,
      weight: ui.FontWeight.w600,
    );
    final area = ui.Rect.fromLTRB(
      r.left + 24 * k,
      r.top + 64 * k,
      r.right - 24 * k,
      r.bottom - 44 * k,
    );
    final totals = [for (final row in data) row.fold<int>(0, (a, b) => a + b)];
    final maxTotal = totals.reduce(math.max).toDouble();
    final slot = area.width / totals.length;
    for (var i = 0; i < totals.length; i++) {
      final hgt = area.height * totals[i] / maxTotal;
      final bar = ui.Rect.fromLTWH(
        area.left + i * slot + slot * 0.2,
        area.bottom - hgt,
        slot * 0.6,
        hgt,
      );
      canvas.drawRRect(
        ui.RRect.fromRectAndCorners(
          bar,
          topLeft: ui.Radius.circular(8 * k),
          topRight: ui.Radius.circular(8 * k),
        ),
        ui.Paint()
          ..shader = _gradient(
            bar,
            i == totals.length - 1 ? _green : const ui.Color(0xFF9ADFC1),
            i == totals.length - 1 ? const ui.Color(0xFF168A5A) : const ui.Color(0xFFC9F0DF),
            vertical: true,
          ),
      );
    }
    _line2(
      canvas,
      ui.Offset(area.left, area.bottom),
      ui.Offset(area.right, area.bottom),
      _line,
      1.5 * k,
    );
  }

  // Schedule -----------------------------------------------------------------

  void _agenda(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final k = l.k;
    final r = l.agenda;
    final b = _frame(canvas, l, r, _t('日程', 'Schedule'));
    canvas.save();
    canvas.clipRect(b);
    final items = chinese
        ? const [('10:30', '设计评审'), ('14:00', '发布会彩排'), ('16:30', '周报同步')]
        : const [
            ('10:30', 'Design review'),
            ('14:00', 'Launch rehearsal'),
            ('16:30', 'Weekly sync'),
          ];
    final colors = [_violet, _rose, _green];
    for (var i = 0; i < items.length; i++) {
      final row = ui.Rect.fromLTWH(
        b.left + 18 * k,
        b.top + 20 * k + i * 88 * k,
        b.width - 36 * k,
        74 * k,
      );
      _fill(canvas, row, _wash, 12 * k);
      _fill(
        canvas,
        ui.Rect.fromLTWH(row.left, row.top + 12 * k, 6 * k, row.height - 24 * k),
        colors[i],
        3 * k,
      );
      _text(
        canvas,
        items[i].$1,
        ui.Offset(row.left + 24 * k, row.top + 10 * k),
        19 * k,
        color: _muted,
        weight: ui.FontWeight.w500,
      );
      _text(
        canvas,
        items[i].$2,
        ui.Offset(row.left + 24 * k, row.top + 36 * k),
        22 * k,
        weight: ui.FontWeight.w600,
        maxWidth: row.width - 40 * k,
      );
    }
    canvas.restore();
  }

  void _notes(ui.Canvas canvas, DesktopScene s, DemoLayout l) {
    final k = l.k;
    final b = _frame(canvas, l, l.notes, _t('待办', 'To do'));
    canvas.save();
    canvas.clipRect(b);
    final items = chinese
        ? const [('确认海报终稿', true), ('把素材发给设计部', true), ('预订彩排会议室', false), ('更新销售周报', false)]
        : const [
            ('Confirm the poster', true),
            ('Send assets to design', true),
            ('Book the rehearsal room', false),
            ('Update the sales report', false),
          ];
    for (var i = 0; i < items.length; i++) {
      final y = b.top + 24 * k + i * 56 * k;
      final box = ui.Rect.fromLTWH(b.left + 22 * k, y + 2 * k, 26 * k, 26 * k);
      if (items[i].$2) {
        _fill(canvas, box, _green, 7 * k);
        final tick = ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 3 * k
          ..strokeCap = ui.StrokeCap.round
          ..strokeJoin = ui.StrokeJoin.round
          ..color = _white;
        canvas.drawPath(
          ui.Path()
            ..moveTo(box.left + 7 * k, box.center.dy)
            ..lineTo(box.left + 11.5 * k, box.center.dy + 5 * k)
            ..lineTo(box.right - 6 * k, box.top + 8 * k),
          tick,
        );
      } else {
        _stroke(canvas, box, _faint, 2.4 * k, 7 * k);
      }
      _text(
        canvas,
        items[i].$1,
        ui.Offset(b.left + 64 * k, y),
        21 * k,
        color: items[i].$2 ? _faint : _ink,
        maxWidth: b.width - 84 * k,
      );
    }
    canvas.restore();
  }

  // Chat ---------------------------------------------------------------------

  void _chat(
    ui.Canvas canvas,
    DesktopScene s,
    DemoLayout l,
    ui.Offset hover, {
    ui.Rect? bounds,
  }) {
    final k = l.k;
    final r = bounds ?? l.chat;
    final b = _frame(canvas, l, r, _t('设计部', 'Design team'), floating: bounds == null);
    canvas.save();
    canvas.clipRect(b);
    // Header strip with members.
    final head = ui.Rect.fromLTWH(b.left, b.top, b.width, 56 * k);
    _line2(canvas, head.bottomLeft, head.bottomRight, _line, 1);
    _text(
      canvas,
      _t('4 位成员', '4 members'),
      ui.Offset(b.left + 18 * k, head.top + 14 * k),
      19 * k,
      color: _muted,
    );
    const avatar = [_violet, _rose, _green, _blue];
    for (var i = 0; i < 4; i++) {
      canvas.drawCircle(
        ui.Offset(b.right - 28 * k - i * 26 * k, head.center.dy),
        14 * k,
        ui.Paint()..color = _white,
      );
      canvas.drawCircle(
        ui.Offset(b.right - 28 * k - i * 26 * k, head.center.dy),
        12 * k,
        ui.Paint()..color = avatar[i],
      );
    }
    final input = bounds == null
        ? l.chatInput
        : ui.Rect.fromLTRB(b.left + 14 * k, b.bottom - 58 * k, b.right - 14 * k, b.bottom - 14 * k);
    final lines = chinese
        ? const [
            ('林', '早上好，今天下午有评审', false),
            ('周', '收到，我这边在准备素材', true),
            ('林', '新版首页稿看了吗？', false),
            ('周', '看了，主视觉很好看', true),
            ('林', '下午评审前把素材发我', false),
            ('周', '好的，马上整理', true),
          ]
        : const [
            ('M', 'Good morning, review is this afternoon', false),
            ('L', 'Got it, I am preparing the assets', true),
            ('M', 'Did you see the new homepage draft?', false),
            ('L', 'Yes, the key visual looks great', true),
            ('M', 'Send me the assets before the review', false),
            ('L', 'Sure, putting them together now', true),
          ];
    final messages = [
      ...lines,
      for (final sent in s.demo.sent) (chinese ? '周' : 'L', sent, true),
    ];
    // Bubbles stack upward from the input.
    var y = input.top - 16 * k;
    final shown = messages.reversed.take(6).toList();
    for (final (who, text, mine) in shown) {
      final maxW = b.width * 0.66;
      final p = _para(text, 20 * k, mine ? _white : _ink, maxWidth: maxW - 28 * k, maxLines: 3);
      final h = p.height + 22 * k;
      final w = p.longestLine + 28 * k;
      y -= h;
      if (y < head.bottom + 6 * k) break;
      final bubble = mine
          ? ui.Rect.fromLTWH(b.right - 20 * k - 40 * k - w, y, w, h)
          : ui.Rect.fromLTWH(b.left + 20 * k + 40 * k, y, w, h);
      _fill(canvas, bubble, mine ? _blue : const ui.Color(0xFFF0F2F7), 14 * k);
      canvas.drawParagraph(p, ui.Offset(bubble.left + 14 * k, bubble.top + 11 * k));
      final ac = ui.Offset(mine ? b.right - 34 * k : b.left + 34 * k, bubble.bottom - 17 * k);
      canvas.drawCircle(ac, 16 * k, ui.Paint()..color = mine ? _blue : _rose);
      _centered(
        canvas,
        who,
        ui.Rect.fromCenter(center: ac, width: 32 * k, height: 32 * k),
        16 * k,
        color: _white,
        weight: ui.FontWeight.w600,
      );
      y -= 12 * k;
    }
    // Input field.
    final focused = s.demo.focus == DemoFocus.chat;
    _fill(canvas, input, const ui.Color(0xFFF4F5F9), 12 * k);
    if (focused) _stroke(canvas, input, _blue, 2 * k, 12 * k);
    final typed = focused ? s.typed : '';
    if (typed.isEmpty) {
      _text(
        canvas,
        _t('输入消息…', 'Type a message…'),
        ui.Offset(input.left + 16 * k, input.top + 9 * k),
        20 * k,
        color: _faint,
      );
    } else {
      final width = _text(
        canvas,
        typed,
        ui.Offset(input.left + 16 * k, input.top + 9 * k),
        20 * k,
        maxWidth: input.width - 90 * k,
      );
      if ((s.t * 2).floor().isEven) {
        _fill(
          canvas,
          ui.Rect.fromLTWH(input.left + 18 * k + width, input.top + 9 * k, 2.2 * k, 26 * k),
          _blue,
        );
      }
    }
    canvas.drawCircle(
      ui.Offset(input.right - 24 * k, input.center.dy),
      15 * k,
      ui.Paint()..color = _blue,
    );
    canvas.restore();
  }

  // Folder -------------------------------------------------------------------

  void _files(
    ui.Canvas canvas,
    DesktopScene s,
    DemoLayout l,
    ui.Offset hover, {
    ui.Rect? bounds,
  }) {
    final k = l.k;
    final r = bounds ?? l.files;
    final b = _frame(canvas, l, r, _t('发布会素材', 'Launch assets'), floating: bounds == null);
    canvas.save();
    canvas.clipRect(b);
    // Toolbar: navigation glyphs, the place, and the search field.
    final search = bounds == null
        ? l.filesSearch
        : ui.Rect.fromLTWH(
            b.right - b.width * 0.42 - 16 * k,
            b.top + 10 * k,
            b.width * 0.42,
            38 * k,
          );
    final nav = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2.6 * k
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round
      ..color = _muted;
    canvas.drawPath(
      ui.Path()
        ..moveTo(b.left + 30 * k, b.top + 20 * k)
        ..lineTo(b.left + 22 * k, b.top + 29 * k)
        ..lineTo(b.left + 30 * k, b.top + 38 * k),
      nav,
    );
    canvas.drawPath(
      ui.Path()
        ..moveTo(b.left + 52 * k, b.top + 20 * k)
        ..lineTo(b.left + 60 * k, b.top + 29 * k)
        ..lineTo(b.left + 52 * k, b.top + 38 * k),
      nav..color = _faint,
    );
    _text(
      canvas,
      _t('图片 › 发布会素材', 'Pictures › Launch assets'),
      ui.Offset(b.left + 78 * k, b.top + 16 * k),
      19 * k,
      color: _muted,
      maxWidth: search.left - b.left - 90 * k,
    );
    final searching = s.demo.focus == DemoFocus.search;
    _fill(canvas, search, _wash, 10 * k);
    if (searching) _stroke(canvas, search, _amber, 2 * k, 10 * k);
    canvas.drawCircle(
      ui.Offset(search.left + 20 * k, search.center.dy - 1 * k),
      6.5 * k,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.2 * k
        ..color = _muted,
    );
    final query = searching ? s.typed : '';
    if (query.isEmpty) {
      _text(
        canvas,
        _t('搜索', 'Search'),
        ui.Offset(search.left + 40 * k, search.top + 5 * k),
        19 * k,
        color: _faint,
      );
    } else {
      final width = _text(
        canvas,
        query,
        ui.Offset(search.left + 40 * k, search.top + 5 * k),
        19 * k,
        maxWidth: search.width - 54 * k,
      );
      if ((s.t * 2).floor().isEven) {
        _fill(
          canvas,
          ui.Rect.fromLTWH(search.left + 42 * k + width, search.top + 6 * k, 2 * k, 26 * k),
          _amber,
        );
      }
    }
    _line2(canvas, ui.Offset(b.left, b.top + 58 * k), ui.Offset(b.right, b.top + 58 * k), _line, 1);

    final grid = ui.Rect.fromLTRB(
      b.left + 14 * k,
      b.top + 62 * k,
      b.right - 14 * k,
      b.bottom - 12 * k,
    );
    final cw = grid.width / 3;
    final ch = grid.height / 2;
    for (var i = 0; i < mockDemoLaunchFiles.length; i++) {
      final file = mockDemoLaunchFiles[i];
      final cell = ui.Rect.fromLTWH(
        grid.left + (i % 3) * cw,
        grid.top + (i ~/ 3) * ch,
        cw,
        ch,
      ).deflate(4 * k);
      final matches = query.isEmpty || _name(file).toLowerCase().contains(query.toLowerCase());
      final selected = s.demo.selectedFile == i;
      final hovered = cell.contains(hover) && bounds == null;
      if (selected) {
        _fill(canvas, cell, const ui.Color(0xFFFFF1D6), 10 * k);
        _stroke(canvas, cell, _amber, 2 * k, 10 * k);
      } else if (hovered) {
        _fill(canvas, cell, _wash, 10 * k);
      }
      canvas.saveLayer(
        cell,
        ui.Paint()..color = ui.Color.fromARGB(matches ? 255 : 70, 255, 255, 255),
      );
      final icon = ui.Rect.fromCenter(
        center: ui.Offset(cell.center.dx, cell.top + cell.height * 0.4),
        width: math.min(cell.width * 0.5, cell.height * 0.55),
        height: math.min(cell.height * 0.5, cell.width * 0.4),
      );
      _thumbnail(canvas, icon, file.kind, i, k);
      _centered(
        canvas,
        _name(file),
        ui.Rect.fromLTWH(cell.left, cell.bottom - 40 * k, cell.width, 34 * k),
        19 * k,
        weight: selected ? ui.FontWeight.w600 : ui.FontWeight.w400,
      );
      canvas.restore();
    }
    canvas.restore();
  }

  void _thumbnail(ui.Canvas canvas, ui.Rect r, MockDemoFileKind kind, int index, double k) {
    switch (kind) {
      case MockDemoFileKind.image:
        final a = index == 0 ? const ui.Color(0xFF7B5CF5) : const ui.Color(0xFF14B8C4);
        final c = index == 0 ? const ui.Color(0xFFEF5B8A) : const ui.Color(0xFF8CE0A8);
        _shadow(canvas, r, 8 * k, 12 * k, dy: 3 * k, alpha: 40);
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(r, ui.Radius.circular(8 * k)),
          ui.Paint()..shader = _gradient(r, a, c),
        );
        canvas.drawCircle(
          r.center.translate(r.width * 0.2, -r.height * 0.12),
          r.height * 0.2,
          ui.Paint()..color = const ui.Color(0x55FFFFFF),
        );
        canvas.drawPath(
          ui.Path()
            ..moveTo(r.left, r.bottom)
            ..lineTo(r.left + r.width * 0.34, r.bottom - r.height * 0.4)
            ..lineTo(r.left + r.width * 0.55, r.bottom - r.height * 0.18)
            ..lineTo(r.left + r.width * 0.74, r.bottom - r.height * 0.34)
            ..lineTo(r.right, r.bottom)
            ..close(),
          ui.Paint()..color = const ui.Color(0x33FFFFFF),
        );
      case MockDemoFileKind.folder:
        final tab = ui.Rect.fromLTWH(r.left, r.top, r.width * 0.4, r.height * 0.22);
        _fill(canvas, tab, const ui.Color(0xFFE8A62B), 6 * k);
        final body = ui.Rect.fromLTWH(r.left, r.top + r.height * 0.12, r.width, r.height * 0.88);
        canvas.drawRRect(
          ui.RRect.fromRectAndRadius(body, ui.Radius.circular(8 * k)),
          ui.Paint()
            ..shader = _gradient(
              body,
              const ui.Color(0xFFFFCB5C),
              const ui.Color(0xFFF5A524),
              vertical: true,
            ),
        );
      case MockDemoFileKind.document:
      case MockDemoFileKind.sheet:
        final page = ui.Rect.fromCenter(center: r.center, width: r.height * 0.74, height: r.height);
        _shadow(canvas, page, 6 * k, 10 * k, dy: 3 * k, alpha: 36);
        _fill(canvas, page, _white, 6 * k);
        _stroke(canvas, page, _line, 1.4 * k, 6 * k);
        final accent = kind == MockDemoFileKind.sheet ? _green : _blue;
        _fill(
          canvas,
          ui.Rect.fromLTWH(page.left, page.top, page.width, page.height * 0.22),
          accent,
          6 * k,
        );
        for (var i = 0; i < 3; i++) {
          _bar(
            canvas,
            page.left + page.width * 0.16,
            page.top + page.height * (0.4 + i * 0.16),
            page.width * (i == 2 ? 0.4 : 0.68),
            5 * k,
          );
        }
    }
  }
}
