import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'phone_link_stage.dart';

// The made-up desktops of the scenes with a phone and the computers it controls. Each is a
// function of the second of the scene, so that the computer on the stage and the picture on
// the phone always agree. The writing is large, because a phone shows it small.

const _ink = Color(0xFF1C2333);
const _muted = Color(0xFF6B7488);
const _line = Color(0xFFE4E8F1);

const _loadLabel = Words('负载', 'Load');
const _trafficLabel = Words('流量', 'Traffic');

/// Draws text and boxes, and keeps the laid out text for the next picture.
class DeskBrush {
  DeskBrush({required this.chinese, required this.fontFamily});

  final bool chinese;
  final String fontFamily;
  final _laid = <(String, double, int, int, double), TextPainter>{};

  TextPainter _lay(String text, double size, Color color, FontWeight weight, double width) =>
      _laid.putIfAbsent(
        (text, size, color.toARGB32(), weight.value, width),
        () => TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(
              fontFamily: fontFamily,
              fontSize: size,
              height: 1.3,
              color: color,
              fontWeight: weight,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: width),
      );

  double width(String text, double size, {FontWeight weight = FontWeight.w400}) =>
      _lay(text, size, _ink, weight, 4000).width;

  /// Writes [text] with the middle of its line at [at]; [align] is -1, 0 or 1 for [at] as its
  /// left end, centre or right end.
  void text(
    Canvas canvas,
    String text,
    Offset at,
    double size, {
    Color color = _ink,
    FontWeight weight = FontWeight.w400,
    double maxWidth = 4000,
    double align = -1,
  }) {
    final p = _lay(text, size, color, weight, maxWidth);
    p.paint(canvas, at - Offset(p.width * (align + 1) / 2, p.height / 2));
  }

  void box(Canvas canvas, Rect rect, Color color, [double radius = 0]) => canvas.drawRRect(
    RRect.fromRectAndRadius(rect, Radius.circular(radius)),
    Paint()..color = color,
  );

  void edge(Canvas canvas, Rect rect, Color color, double width, [double radius = 0]) =>
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color,
      );

  void window(Canvas canvas, Rect rect, {Color color = Colors.white, double radius = 26}) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.shift(const Offset(0, 22)), Radius.circular(radius)),
      Paint()
        ..color = const Color(0x4D1B1E3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 30),
    );
    box(canvas, rect, color, radius);
  }

  void check(Canvas canvas, Offset center, double size, Color color, [double drawn = 1]) {
    if (drawn <= 0) return;
    final path = Path()
      ..moveTo(center.dx - size * 0.42, center.dy + size * 0.02)
      ..lineTo(center.dx - size * 0.1, center.dy + size * 0.33)
      ..lineTo(center.dx + size * 0.44, center.dy - size * 0.32);
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * drawn.clamp(0, 1)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = size * 0.19
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
  }

  // The Mac ------------------------------------------------------------------

  /// A warm wallpaper, a bar with menus at the top and a row of applications at the bottom.
  void _macDesktop(Canvas canvas, String app, String time) {
    final all = Offset.zero & kRemote;
    canvas.drawRect(
      all,
      Paint()
        ..shader = ui.Gradient.linear(
          all.topLeft,
          all.bottomRight,
          const [Color(0xFFFFC08A), Color(0xFFFF8A8A), Color(0xFFB26BE8), Color(0xFF6E5BE6)],
          const [0, 0.35, 0.72, 1],
        ),
    );
    void light(Offset at, double r, Color color) => canvas.drawCircle(
      at,
      r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.4),
    );
    light(const Offset(1500, 120), 380, const Color(0x66FFE3B8));
    light(const Offset(300, 1000), 420, const Color(0x55FF6FA5));

    canvas.drawRect(const Rect.fromLTWH(0, 0, 1920, 46), Paint()..color = const Color(0xB3FFFFFF));
    canvas.drawCircle(const Offset(40, 23), 9, Paint()..color = _ink);
    text(canvas, app, const Offset(72, 23), 25, weight: FontWeight.w700);
    var x = 72 + width(app, 25, weight: FontWeight.w700) + 36;
    for (final menu in chinese ? const ['文件', '编辑', '显示'] : const ['File', 'Edit', 'View']) {
      text(canvas, menu, Offset(x, 23), 25);
      x += width(menu, 25) + 34;
    }
    text(canvas, time, const Offset(1886, 23), 26, weight: FontWeight.w600, align: 1);

    const icons = [
      Color(0xFF3F7BF5),
      Color(0xFFFFA63D),
      Color(0xFF2FB98A),
      Color(0xFFF0628D),
      Color(0xFF8B6CF0),
      Color(0xFF33B5D8),
    ];
    const size = 66.0;
    final dock = Rect.fromCenter(
      center: const Offset(960, 1023),
      width: icons.length * (size + 20) + 20,
      height: 88,
    );
    box(canvas, dock, const Color(0x73FFFFFF), 28);
    for (final (i, color) in icons.indexed) {
      final r = Rect.fromLTWH(dock.left + 20 + i * (size + 20), dock.top + 11, size, size);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(18)),
        Paint()
          ..shader = ui.Gradient.linear(r.topLeft, r.bottomRight, [
            Color.lerp(color, Colors.white, 0.3)!,
            color,
          ]),
      );
      canvas.drawCircle(r.center, 13, Paint()..color = const Color(0xD9FFFFFF));
    }
  }

  void _dots(Canvas canvas, Offset at) {
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(at + Offset(i * 32.0, 0), 9, Paint()..color = const Color(0xFFC9CFDD));
    }
  }

  static const _jobs = [
    Words('海报送去印刷', 'Posters to the printer'),
    Words('确认舞台灯光', 'Check the stage lights'),
    Words('彩排改到下午 3 点', 'Rehearsal moved to 3 pm'),
    Words('给嘉宾发路线图', 'Send guests the map'),
  ];

  static const _list = Rect.fromLTWH(80, 100, 1090, 840);
  static Rect _job(int i) => Rect.fromLTWH(_list.left + 60, _list.top + 268 + i * 134, 970, 112);

  /// The second entry of the list, which the phone ticks.
  static Rect get jobRow => _job(1);

  /// The designer's Mac: a list of things to do, whose second entry is ticked at [ticked],
  /// and the poster they are about.
  void mac(Canvas canvas, double now, {required double ticked}) {
    _macDesktop(canvas, const Words('待办', 'To-do').of(chinese), '10:08');
    window(canvas, _list);
    _dots(canvas, _list.topLeft + const Offset(48, 46));
    final tick = ramp(now, ticked, ticked + 0.3, Curves.easeOut);
    text(
      canvas,
      const Words('发布会筹备', 'Launch checklist').of(chinese),
      _list.topLeft + const Offset(60, 134),
      76,
      weight: FontWeight.w800,
    );
    final left = tick > 0.5 ? 2 : 3;
    text(
      canvas,
      chinese ? '还差 $left 项' : '$left left to do',
      _list.topLeft + const Offset(62, 216),
      38,
      color: _muted,
      weight: FontWeight.w500,
    );
    for (final (i, job) in _jobs.indexed) {
      final row = _job(i);
      final done = i == 0
          ? 1.0
          : i == 1
          ? tick
          : 0.0;
      if (i == 1) {
        box(
          canvas,
          row,
          Color.lerp(const Color(0xFFF3F5FA), const Color(0xFFDDF6E9), tick)!,
          26,
        );
        if (tick > 0) {
          edge(canvas, row.deflate(2), const Color(0xFF22B07D).withValues(alpha: tick), 4, 24);
        }
      }
      final mark = Rect.fromCenter(
        center: row.centerLeft + const Offset(56, 0),
        width: 58,
        height: 58,
      );
      if (done < 1) edge(canvas, mark.deflate(2.5), const Color(0xFFA9B2C6), 5, 17);
      if (done > 0) {
        box(
          canvas,
          Rect.fromCenter(center: mark.center, width: 58 * done, height: 58 * done),
          const Color(0xFF22B07D),
          17,
        );
        check(canvas, mark.center, 36, Colors.white, done);
      }
      final words = job.of(chinese);
      final at = row.centerLeft + const Offset(118, 0);
      final color = Color.lerp(
        _ink,
        i == 0 ? const Color(0xFF98A1B3) : const Color(0xFF1B7F5C),
        done,
      )!;
      text(canvas, words, at, 54, color: color, weight: FontWeight.w600, maxWidth: 830);
      if (i == 0) {
        box(
          canvas,
          Rect.fromLTWH(at.dx, at.dy, width(words, 54, weight: FontWeight.w600), 4),
          const Color(0xFF98A1B3),
        );
      }
    }
    _poster(canvas, const Rect.fromLTWH(1240, 130, 590, 780));
  }

  void _poster(Canvas canvas, Rect r) {
    window(canvas, r, radius: 20);
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(r, const Radius.circular(20)))
      ..drawRect(
        r,
        Paint()
          ..shader = ui.Gradient.linear(
            r.topCenter,
            r.bottomCenter,
            const [Color(0xFF2B2A77), Color(0xFF7A4AC9), Color(0xFFFF8E6E), Color(0xFFFFD08A)],
            const [0, 0.4, 0.75, 1],
          ),
      )
      ..drawCircle(
        r.center + const Offset(0, 130),
        165,
        Paint()
          ..shader = ui.Gradient.linear(
            r.center + const Offset(0, -40),
            r.center + const Offset(0, 300),
            const [Color(0xFFFFF3C4), Color(0xFFFFA95E)],
          ),
      );
    for (var i = 0; i < 4; i++) {
      final y = r.bottom - 190 + i * 46.0;
      final path = Path()..moveTo(r.left, r.bottom);
      for (var x = 0.0; x <= r.width; x += 10) {
        path.lineTo(r.left + x, y + math.sin(x / r.width * math.pi * 2.2 + i * 1.3) * 22);
      }
      path.lineTo(r.right, r.bottom);
      canvas.drawPath(
        path,
        Paint()
          ..color = Color.lerp(const Color(0xFF8E4BC2), const Color(0xFF2C2468), i / 3)!.withValues(
            alpha: 0.75,
          ),
      );
    }
    canvas.restore();
    text(
      canvas,
      const Words('晨光', 'Daybreak').of(chinese),
      Offset(r.center.dx, r.top + 140),
      chinese ? 128 : 104,
      color: Colors.white,
      weight: FontWeight.w800,
      align: 0,
    );
    text(
      canvas,
      const Words('新品发布会', 'Launch day').of(chinese),
      Offset(r.center.dx, r.top + 246),
      46,
      color: const Color(0xE6FFFFFF),
      weight: FontWeight.w600,
      align: 0,
    );
  }

  // The writer ---------------------------------------------------------------

  /// The text in the writer's window, and the middle of its last line.
  static const writerColumn = Rect.fromLTWH(600, 130, 780, 800);
  static const _writerLine = 690.0;

  /// The Mac with a speech half written: [typed] stands on the last line, before the caret,
  /// with [fading] behind it on its way out.
  void writer(
    Canvas canvas,
    double now, {
    required String time,
    required String typed,
    required String fading,
    required double fade,
  }) {
    _macDesktop(canvas, const Words('写作', 'Writer').of(chinese), time);
    const w = Rect.fromLTWH(150, 84, 1620, 870);
    window(canvas, w);
    // The list of texts at the left.
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(w.left, w.top, 370, w.height),
        topLeft: const Radius.circular(26),
        bottomLeft: const Radius.circular(26),
      ),
      Paint()..color = const Color(0xFFF4F1FA),
    );
    _dots(canvas, w.topLeft + const Offset(44, 46));
    for (final (i, name) in const [
      Words('主持稿', 'Opening speech'),
      Words('嘉宾名单', 'Guest list'),
      Words('流程表', 'Run of show'),
    ].indexed) {
      final row = Rect.fromLTWH(w.left + 24, w.top + 112 + i * 92, 322, 76);
      if (i == 0) box(canvas, row, const Color(0xFFDDD3FA), 18);
      text(
        canvas,
        name.of(chinese),
        row.centerLeft + const Offset(26, 0),
        36,
        color: i == 0 ? const Color(0xFF4A31A8) : _muted,
        weight: i == 0 ? FontWeight.w700 : FontWeight.w500,
        maxWidth: 280,
      );
    }

    final x = writerColumn.left;
    text(
      canvas,
      const Words('发布会主持稿', 'Opening speech').of(chinese),
      Offset(x, 214),
      72,
      weight: FontWeight.w800,
    );
    text(
      canvas,
      const Words('第 2 稿 · 林悦', 'Second draft · Mia Chen').of(chinese),
      Offset(x, 300),
      34,
      color: _muted,
    );
    box(canvas, Rect.fromLTWH(x, 350, writerColumn.width, 3), _line);
    const lines = [
      Words('各位来宾，上午好！', 'Good morning, everyone!'),
      Words('欢迎来到今年的新品发布会。', 'Welcome to our launch day.'),
      Words('我们带来了三件新作品。', 'We have three new things to show.'),
    ];
    for (final (i, words) in lines.indexed) {
      text(canvas, words.of(chinese), Offset(x, 426 + i * 88), 47, color: const Color(0xFF39425A));
    }
    // The line that is being written.
    final row = Rect.fromLTWH(x - 26, _writerLine - 44, writerColumn.width + 40, 88);
    box(canvas, row, const Color(0xFFEFEAFE), 16);
    box(canvas, Rect.fromLTWH(row.left, row.top, 8, row.height), const Color(0xFF7B5CF5), 4);
    final at = Offset(x, _writerLine);
    text(canvas, typed, at, 47, weight: FontWeight.w700);
    final end = x + width(typed, 47, weight: FontWeight.w700);
    if (fade > 0) {
      text(
        canvas,
        fading,
        Offset(end, _writerLine),
        47,
        color: _ink.withValues(alpha: fade),
        weight: FontWeight.w700,
      );
    }
    if (now % 1 < 0.6) {
      final caret = end + width(fading, 47, weight: FontWeight.w700) * (fade > 0.5 ? 1 : 0);
      box(
        canvas,
        Rect.fromLTWH(caret + 5, _writerLine - 31, 6, 62),
        const Color(0xFF6A45F0),
        3,
      );
    }
  }

  // The front desk -----------------------------------------------------------

  static const _desk = Rect.fromLTWH(70, 56, 1780, 910);
  static Rect _visit(int i) =>
      Rect.fromLTWH(_desk.left + 500, _desk.top + 128 + i * 190, 1230, 168);

  /// The button that checks the visitor in.
  static Rect get checkIn => Rect.fromCenter(
    center: _visit(2).centerRight - const Offset(150, 0),
    width: 230,
    height: 104,
  );

  /// The front desk computer: the visitors of the day. The third arrives at [arrived] and is
  /// checked in at [checked]; [undo] takes that back at the end of a loop.
  void frontDesk(
    Canvas canvas,
    double now, {
    required double arrived,
    required double checked,
    double undo = 0,
  }) {
    final all = Offset.zero & kRemote;
    canvas.drawRect(
      all,
      Paint()
        ..shader = ui.Gradient.linear(
          all.topLeft,
          all.bottomRight,
          const [Color(0xFF0C5B8F), Color(0xFF0E8CB0), Color(0xFF22B8A7)],
          const [0, 0.55, 1],
        ),
    );
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        Offset(1600 - i * 60, 1040),
        640 - i * 170,
        Paint()..color = const Color(0x14FFFFFF),
      );
    }
    final came = ramp(now, arrived, arrived + 0.35, Curves.easeOut) * (1 - undo);
    final done = ramp(now, checked, checked + 0.3, Curves.easeOut) * (1 - undo);

    window(canvas, _desk, radius: 14);
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(_desk.left, _desk.top, _desk.width, 92),
        topLeft: const Radius.circular(14),
        topRight: const Radius.circular(14),
      ),
      Paint()..color = const Color(0xFFE3F2F6),
    );
    text(
      canvas,
      const Words('访客登记', 'Visitors today').of(chinese),
      _desk.topLeft + const Offset(40, 46),
      46,
      weight: FontWeight.w800,
      color: const Color(0xFF0B4A66),
    );
    final glyph = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = const Color(0xFF3C6478);
    final right = _desk.topRight + const Offset(-46, 46);
    canvas
      ..drawLine(right + const Offset(-11, -11), right + const Offset(11, 11), glyph)
      ..drawLine(right + const Offset(-11, 11), right + const Offset(11, -11), glyph)
      ..drawRect(
        Rect.fromCenter(center: right + const Offset(-72, 0), width: 22, height: 22),
        glyph,
      )
      ..drawLine(right + const Offset(-156, 0), right + const Offset(-134, 0), glyph);

    // How many are in.
    final ring = Offset(_desk.left + 250, _desk.top + 400);
    const radius = 150.0;
    final part = ui.lerpDouble(5, 6, done)! / 8;
    canvas
      ..drawCircle(
        ring,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 38
          ..color = const Color(0xFFE2EEF1),
      )
      ..drawArc(
        Rect.fromCircle(center: ring, radius: radius),
        -math.pi / 2,
        math.pi * 2 * part,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 38
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFF12A08B),
      );
    text(
      canvas,
      '${done > 0.5 ? 6 : 5}/8',
      ring - const Offset(0, 4),
      92,
      weight: FontWeight.w800,
      align: 0,
      color: const Color(0xFF0B4A66),
    );
    text(
      canvas,
      const Words('已签到', 'Checked in').of(chinese),
      ring + const Offset(0, 226),
      42,
      color: _muted,
      weight: FontWeight.w600,
      align: 0,
    );

    const visits = [
      ('09:30', Words('花艺布置', 'Flowers')),
      ('09:45', Words('摄影团队', 'Photo crew')),
      ('10:10', Words('设备送货', 'Stage delivery')),
      ('10:30', Words('媒体签到', 'Press')),
    ];
    for (final (i, (time, name)) in visits.indexed) {
      final row = _visit(i);
      final hot = i == 2 ? came * (1 - done) : 0.0;
      box(
        canvas,
        row,
        Color.lerp(
          i == 2
              ? Color.lerp(const Color(0xFFF5F9FA), const Color(0xFFDFF6EC), done)
              : const Color(0xFFF5F9FA),
          const Color(0xFFFFEFC9),
          hot,
        )!,
        24,
      );
      if (hot > 0) {
        edge(canvas, row.deflate(2.5), const Color(0xFFF5A524).withValues(alpha: hot), 5, 22);
      }
      text(
        canvas,
        time,
        row.centerLeft + const Offset(44, 0),
        46,
        color: _muted,
        weight: FontWeight.w600,
      );
      text(
        canvas,
        name.of(chinese),
        row.centerLeft + const Offset(230, 0),
        62,
        weight: FontWeight.w700,
        maxWidth: 640,
      );
      final status = row.centerRight - const Offset(150, 0);
      void pill(Words words, Color back, Color front, double alpha) {
        if (alpha <= 0) return;
        final rect = Rect.fromCenter(center: status, width: 230, height: 88);
        box(canvas, rect, back.withValues(alpha: alpha), 44);
        text(
          canvas,
          words.of(chinese),
          status,
          chinese ? 42 : 36,
          align: 0,
          color: front.withValues(alpha: alpha),
          weight: FontWeight.w700,
        );
      }

      const inside = Words('已签到', 'Checked in');
      const green = Color(0xFFCDF0DF);
      const greenInk = Color(0xFF0F7752);
      const later = Words('未到', 'Expected');
      if (i < 2) {
        pill(inside, green, greenInk, 1);
      } else if (i == 3) {
        pill(later, const Color(0xFFE4EAF0), _muted, 1);
      } else {
        pill(later, const Color(0xFFE4EAF0), _muted, 1 - came);
        if (came > 0 && done < 1) {
          final a = came * (1 - done);
          box(canvas, checkIn, const Color(0xFF1668E3).withValues(alpha: a), 24);
          text(
            canvas,
            const Words('签到', 'Check in').of(chinese),
            checkIn.center,
            chinese ? 54 : 44,
            align: 0,
            color: Colors.white.withValues(alpha: a),
            weight: FontWeight.w800,
          );
        }
        pill(inside, const Color(0xFF12A06F), Colors.white, done);
      }
    }

    // The bar at the bottom.
    canvas.drawRect(
      const Rect.fromLTWH(0, 1010, 1920, 70),
      Paint()..color = const Color(0xE60B3047),
    );
    const icons = [
      Color(0xFF6FD3FF),
      Color(0xFFFFC46B),
      Color(0xFF7BE0B8),
      Color(0xFFFF9FA8),
      Color(0xFFB9A6FF),
    ];
    for (final (i, color) in icons.indexed) {
      box(canvas, Rect.fromLTWH(790 + i * 72.0, 1024, 42, 42), color, 12);
    }
    text(
      canvas,
      '10:08',
      const Offset(1880, 1045),
      30,
      color: Colors.white,
      weight: FontWeight.w600,
      align: 1,
    );
  }

  // The server ---------------------------------------------------------------

  /// The lab server: dark, with curves that keep moving and come round every eight seconds.
  void server(Canvas canvas, double now) {
    canvas.drawRect(Offset.zero & kRemote, Paint()..color = const Color(0xFF0B1120));
    canvas.drawRect(const Rect.fromLTWH(0, 0, 1920, 84), Paint()..color = const Color(0xFF141D33));
    canvas.drawCircle(const Offset(56, 42), 13, Paint()..color = const Color(0xFF3DE0A2));
    text(
      canvas,
      const Words('服务器运行正常', 'All systems normal').of(chinese),
      const Offset(92, 42),
      40,
      color: Colors.white,
      weight: FontWeight.w700,
    );
    text(
      canvas,
      '10:08',
      const Offset(1876, 42),
      32,
      color: const Color(0xFFB4C0DC),
      weight: FontWeight.w600,
      align: 1,
    );
    double wave(double x, double shift) {
      final a = (x + now / 8) * math.pi * 2;
      return 0.5 +
          0.2 * math.sin(a * 1 + shift) +
          0.13 * math.sin(a * 3 + shift * 2.1) +
          0.08 * math.sin(a * 7 + shift * 0.7);
    }

    final tiles = [
      (const Words('处理器', 'CPU'), wave(1, 0), const Color(0xFF3DE0C2)),
      (const Words('内存', 'Memory'), 0.61, const Color(0xFF6FA8FF)),
      (const Words('磁盘', 'Disk'), 0.44, const Color(0xFFC79BFF)),
    ];
    for (final (i, (name, value, color)) in tiles.indexed) {
      final r = Rect.fromLTWH(50 + i * 614.0, 126, 592, 250);
      box(canvas, r, const Color(0xFF141D33), 24);
      text(
        canvas,
        name.of(chinese),
        r.topLeft + const Offset(40, 56),
        42,
        color: const Color(0xFFA9B6D3),
      );
      text(
        canvas,
        '${(value * 100).round()}%',
        r.topLeft + const Offset(38, 134),
        90,
        color: Colors.white,
        weight: FontWeight.w800,
      );
      final bar = Rect.fromLTWH(r.left + 40, r.bottom - 46, r.width - 80, 18);
      box(canvas, bar, const Color(0xFF26324F), 9);
      box(canvas, Rect.fromLTWH(bar.left, bar.top, bar.width * value, 18), color, 9);
    }

    const graph = Rect.fromLTWH(50, 412, 1820, 616);
    box(canvas, graph, const Color(0xFF141D33), 24);
    for (var i = 1; i < 5; i++) {
      canvas.drawRect(
        Rect.fromLTWH(graph.left + 40, graph.top + i * graph.height / 5, graph.width - 80, 2),
        Paint()..color = const Color(0xFF232F4C),
      );
    }
    for (final (shift, color, scale) in const [
      (2.4, Color(0xFFB388FF), 0.62),
      (0.0, Color(0xFF3DE0C2), 0.95),
    ]) {
      final path = Path();
      for (var x = 0; x <= 300; x++) {
        final px = graph.left + 40 + (graph.width - 80) * x / 300;
        final py = graph.bottom - 60 - wave(x / 300, shift) * (graph.height - 150) * scale;
        x == 0 ? path.moveTo(px, py) : path.lineTo(px, py);
      }
      final area = Path.from(path)
        ..lineTo(graph.right - 40, graph.bottom - 40)
        ..lineTo(graph.left + 40, graph.bottom - 40)
        ..close();
      canvas
        ..drawPath(
          area,
          Paint()
            ..shader = ui.Gradient.linear(graph.topCenter, graph.bottomCenter, [
              color.withValues(alpha: 0.42),
              color.withValues(alpha: 0),
            ]),
        )
        ..drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 8
            ..strokeJoin = StrokeJoin.round
            ..color = color,
        );
    }
    var x = graph.left + 44;
    for (final (words, color) in const [
      (_loadLabel, Color(0xFF3DE0C2)),
      (_trafficLabel, Color(0xFFB388FF)),
    ]) {
      canvas.drawCircle(Offset(x + 12, graph.top + 50), 11, Paint()..color = color);
      text(
        canvas,
        words.of(chinese),
        Offset(x + 36, graph.top + 50),
        36,
        color: const Color(0xFFC9D3EA),
      );
      x += 86 + width(words.of(chinese), 36);
    }
  }
}
