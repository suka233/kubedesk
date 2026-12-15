import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

// The fictional Mac of the remote app scene: two demonstration apps (a notes app and a
// browser, which are not any real product), what they look like, the screen of the Mac
// they stand on, and a mock session that sends their pictures.
//
// Everything that is drawn is drawn here once, as vector paths, and used three times:
// as the pictures the pretend host sends for each window, as the picture of the Mac's
// screen in the session, and on the stage next to the controller. So the three always
// agree, at any zoom of the camera.

/// The font the recording loads for every text.
const kDemoFont = 'Media Demo Sans';

/// The words of the demonstration, in the language of the recording.
class DemoWords {
  const DemoWords._(this.zh);

  static const chinese = DemoWords._(true);
  static const english = DemoWords._(false);

  final bool zh;

  String _t(String zhText, String enText) => zh ? zhText : enText;

  String get notesApp => _t('笔记', 'Notes');
  String get browserApp => _t('浏览器', 'Browser');
  String get calendarApp => _t('日历', 'Calendar');
  String get galleryApp => _t('图库', 'Gallery');
  String get docsApp => _t('文档', 'Docs');

  String get notesTitle => _t('本周计划', 'Plan for this week');
  String get roadmapTitle => _t('产品路线图', 'Product roadmap');
  String get calendarTitle => _t('团队日历', 'Team calendar');

  List<String> get noteNames => zh
      ? const ['本周计划', '周会纪要', '购物清单', '读书笔记']
      : const ['Plan for this week', 'Team sync notes', 'Shopping list', 'Reading notes'];
  List<String> get noteDates => zh
      ? const ['11月24日', '11月21日', '11月18日', '11月9日']
      : const ['Nov 24', 'Nov 21', 'Nov 18', 'Nov 9'];

  String get notesAll => _t('全部笔记', 'All notes');
  String get notesDate => _t('11月24日 · 星期二', 'Tuesday, Nov 24');
  List<String> get notesLines => zh
      ? const ['周三　评审新版首页', '周四　和设计部对稿', '周五　发布 v1.2']
      : const ['Wed  Review the home page', 'Thu  Sync with design', 'Fri  Ship v1.2'];

  /// What the person types in the notes window, one character per key.
  String get typedLine => _t('预订周六的会场', 'Book the venue');

  String get roadmapHeading => _t('产品路线图', 'Product roadmap');
  String get roadmapSub => _t('2027 年上半年 · 三件大事', 'First half of 2027 · three bets');
  List<String> get roadmapCards =>
      zh ? const ['新版官网', '移动端', '协作批注'] : const ['New website', 'Mobile app', 'Shared notes'];
  String get roadmapUrl => 'docs.example.com/roadmap';

  String get calendarHeading => _t('团队日历 · 11月', 'Team calendar · November');
  String get calendarUrl => 'team.example.com/calendar';
  List<String> get weekdays =>
      zh ? const ['一', '二', '三', '四', '五', '六', '日'] : const ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  List<String> get calendarEvents =>
      zh ? const ['设计评审', '周会', '发布', '复盘'] : const ['Design review', 'Sync', 'Launch', 'Retro'];

  String get menuFile => _t('文件', 'File');
  String get menuEdit => _t('编辑', 'Edit');
  String get menuView => _t('显示', 'View');
  String get menuWindow => _t('窗口', 'Window');
  String get clock => _t('周二 10:08', 'Tue 10:08');
}

/// The windows the demonstration Mac has.
enum DemoPage {
  notes(101, Size(470, 330)),
  roadmap(201, Size(560, 330)),
  calendar(301, Size(520, 340));

  const DemoPage(this.windowId, this.size);

  /// The window's ID on the pretend host.
  final int windowId;

  /// The size in points.
  final Size size;

  static DemoPage? ofWindow(int id) {
    for (final page in values) {
      if (page.windowId == id) return page;
    }
    return null;
  }
}

/// The pixels of a picture of a window per point: it is a Retina screen.
const kDemoPixelsPerPoint = 2;

/// The radius of the corners of a window, in points.
const kDemoCorner = 12.0;

// ---------------------------------------------------------------------------------
// Text

final _texts = <String, TextPainter>{};

TextPainter _painter(
  String text,
  double size,
  Color color,
  FontWeight weight,
  double? maxWidth,
  TextAlign align,
) => _texts.putIfAbsent('$text|$size|${color.toARGB32()}|${weight.value}|$maxWidth|$align', () {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: kDemoFont,
        fontSize: size,
        color: color,
        fontWeight: weight,
        height: 1.15,
        decoration: TextDecoration.none,
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: align,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth ?? double.infinity);
  return painter;
});

/// Draws [text] with its left edge at [at] and centred vertically on it; with
/// [center] its middle at [at].
void _text(
  Canvas canvas,
  String text,
  Offset at, {
  required double size,
  required Color color,
  FontWeight weight = FontWeight.w400,
  double? maxWidth,
  bool center = false,
  bool right = false,
}) {
  final painter = _painter(
    text,
    size,
    color,
    weight,
    maxWidth,
    center ? TextAlign.center : TextAlign.left,
  );
  var dx = at.dx;
  if (center) dx -= painter.width / 2;
  if (right) dx -= painter.width;
  painter.paint(canvas, Offset(dx, at.dy - painter.height / 2));
}

double _textWidth(String text, double size, FontWeight weight) =>
    _painter(text, size, Colors.black, weight, null, TextAlign.left).width;

// ---------------------------------------------------------------------------------
// Icons

enum DemoIconKind { notes, browser, other }

/// An app icon: a rounded tile with a plain picture on it.
void paintDemoIcon(Canvas canvas, Rect rect, DemoIconKind kind, {Color? tint}) {
  final s = rect.width;
  final shape = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.23));
  final paint = Paint();
  switch (kind) {
    case DemoIconKind.notes:
      canvas.drawRRect(
        shape,
        paint
          ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, const [
            Color(0xFFFFB84D),
            Color(0xFFF0791E),
          ]),
      );
      paint.shader = null;
      // A sheet with a folded corner and two lines of writing.
      final sheet = Rect.fromLTWH(rect.left + s * 0.24, rect.top + s * 0.17, s * 0.52, s * 0.66);
      final fold = s * 0.16;
      canvas
        ..drawPath(
          Path()
            ..moveTo(sheet.left, sheet.top)
            ..lineTo(sheet.right - fold, sheet.top)
            ..lineTo(sheet.right, sheet.top + fold)
            ..lineTo(sheet.right, sheet.bottom)
            ..lineTo(sheet.left, sheet.bottom)
            ..close(),
          paint..color = const Color(0xFFFFFFFF),
        )
        ..drawPath(
          Path()
            ..moveTo(sheet.right - fold, sheet.top)
            ..lineTo(sheet.right - fold, sheet.top + fold)
            ..lineTo(sheet.right, sheet.top + fold)
            ..close(),
          paint..color = const Color(0xFFFFD9AE),
        );
      for (var i = 0; i < 2; i++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              sheet.left + s * 0.08,
              sheet.top + s * (0.27 + i * 0.14),
              s * (i == 0 ? 0.34 : 0.22),
              s * 0.05,
            ),
            Radius.circular(s * 0.025),
          ),
          paint..color = const Color(0xFFF0791E),
        );
      }
    case DemoIconKind.browser:
      canvas.drawRRect(
        shape,
        paint
          ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, const [
            Color(0xFF7C8CFF),
            Color(0xFF3F4FD6),
          ]),
      );
      paint.shader = null;
      final c = rect.center;
      final r = s * 0.28;
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.06
        ..color = const Color(0xF2FFFFFF);
      canvas
        ..drawCircle(c, r, stroke)
        ..drawOval(Rect.fromCenter(center: c, width: r * 1.0, height: r * 2), stroke)
        ..drawLine(c.translate(-r, 0), c.translate(r, 0), stroke);
    case DemoIconKind.other:
      final base = tint ?? const Color(0xFF9AA3B5);
      canvas
        ..drawRRect(
          shape,
          paint
            ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, [
              Color.lerp(base, Colors.white, 0.35)!,
              base,
            ]),
        )
        ..drawCircle(rect.center, s * 0.17, Paint()..color = const Color(0x66FFFFFF));
  }
}

/// The icon as a PNG, which is how the other computer sends it.
Future<Uint8List> demoIconPng(DemoIconKind kind) async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  paintDemoIcon(Canvas(recorder), const Rect.fromLTWH(8, 8, 112, 112), kind);
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// A small picture of a window, as the choice of which window to open shows it.
Future<Uint8List> demoThumbnailPng(DemoPage page, DemoWords words) async {
  const width = 240;
  final size = page.size;
  final height = (width * size.height / size.width).round();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(width / size.width);
  paintDemoWindow(canvas, page, words, active: true);
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

// ---------------------------------------------------------------------------------
// Windows

/// What the notes window shows apart from its fixed text.
class DemoNotesState {
  const DemoNotesState({this.typed = '', this.editing = false, this.caret = true});

  final String typed;

  /// The person is in the text: the new line is there and has a caret.
  final bool editing;
  final bool caret;

  @override
  bool operator ==(Object other) =>
      other is DemoNotesState &&
      other.typed == typed &&
      other.editing == editing &&
      other.caret == caret;

  @override
  int get hashCode => Object.hash(typed, editing, caret);
}

const _lights = [Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)];
const _lightOff = Color(0xFFD3D3D6);

/// Draws one window of the demonstration at the origin, at its own size in points. The
/// corners outside its rounded shape are left alone.
void paintDemoWindow(
  Canvas canvas,
  DemoPage page,
  DemoWords words, {
  required bool active,
  DemoNotesState notes = const DemoNotesState(),
}) {
  final size = page.size;
  final shape = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(kDemoCorner));
  canvas
    ..save()
    ..clipRRect(shape, doAntiAlias: true)
    ..drawRect(Offset.zero & size, Paint()..color = Colors.white);
  switch (page) {
    case DemoPage.notes:
      _notesWindow(canvas, size, words, active, notes);
    case DemoPage.roadmap:
      _roadmapWindow(canvas, size, words, active);
    case DemoPage.calendar:
      _calendarWindow(canvas, size, words, active);
  }
  canvas.restore();
  canvas.drawRRect(
    shape.deflate(0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x24000000),
  );
}

void _trafficLights(Canvas canvas, double y, bool active) {
  for (var i = 0; i < 3; i++) {
    canvas.drawCircle(
      Offset(19 + i * 20.0, y),
      6.2,
      Paint()..color = active ? _lights[i] : _lightOff,
    );
  }
}

void _notesWindow(Canvas canvas, Size size, DemoWords w, bool active, DemoNotesState state) {
  const bar = 44.0;
  const side = 156.0;
  const ink = Color(0xFF2B2A26);
  const soft = Color(0xFF8D897E);
  const line = Color(0xFFE6E1D4);
  const amber = Color(0xFFF2A91E);
  // Title bar.
  canvas
    ..drawRect(Rect.fromLTWH(0, 0, size.width, bar), Paint()..color = const Color(0xFFF4F1EA))
    ..drawRect(Rect.fromLTWH(0, bar - 1, size.width, 1), Paint()..color = line);
  _trafficLights(canvas, bar / 2, active);
  _text(
    canvas,
    w.notesTitle,
    Offset(size.width / 2 + side / 2 - 10, bar / 2),
    size: 13,
    color: active ? ink : soft,
    weight: FontWeight.w600,
    center: true,
    maxWidth: size.width - side - 40,
  );
  // The compose button.
  final compose = Rect.fromCenter(center: Offset(size.width - 28, bar / 2), width: 20, height: 20);
  canvas
    ..drawRRect(
      RRect.fromRectAndRadius(compose, const Radius.circular(5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = soft,
    )
    ..drawLine(
      compose.bottomLeft + const Offset(5, -5),
      compose.topRight + const Offset(-4, 4),
      Paint()
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..color = amber,
    );
  // The list of notes.
  canvas
    ..drawRect(
      Rect.fromLTWH(0, bar, side, size.height - bar),
      Paint()..color = const Color(0xFFF8F6F0),
    )
    ..drawRect(Rect.fromLTWH(side - 1, bar, 1, size.height - bar), Paint()..color = line);
  _text(
    canvas,
    w.notesAll,
    const Offset(16, bar + 20),
    size: 11,
    color: soft,
    weight: FontWeight.w600,
  );
  final names = w.noteNames;
  final dates = w.noteDates;
  for (var i = 0; i < names.length; i++) {
    final top = bar + 38 + i * 48.0;
    if (i == 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(8, top, side - 16, 42),
          const Radius.circular(8),
        ),
        Paint()..color = const Color(0x33F2A91E),
      );
    }
    _text(
      canvas,
      names[i],
      Offset(18, top + 14),
      size: 13,
      color: ink,
      weight: FontWeight.w600,
      maxWidth: side - 32,
    );
    _text(canvas, dates[i], Offset(18, top + 30), size: 11, color: soft, maxWidth: side - 32);
  }
  // The note.
  const left = side + 26.0;
  _text(canvas, w.notesDate, const Offset(left, bar + 22), size: 11, color: soft);
  _text(
    canvas,
    w.noteNames.first,
    const Offset(left, bar + 48),
    size: 22,
    color: ink,
    weight: FontWeight.w700,
    maxWidth: size.width - left - 20,
  );
  final lines = w.notesLines;
  for (var i = 0; i < lines.length; i++) {
    final y = bar + 92 + i * 28.0;
    canvas.drawCircle(Offset(left + 3, y), 2.6, Paint()..color = amber);
    _text(
      canvas,
      lines[i],
      Offset(left + 16, y),
      size: 15,
      color: ink,
      maxWidth: size.width - left - 40,
    );
  }
  if (state.editing || state.typed.isNotEmpty) {
    final y = bar + 92 + lines.length * 28.0;
    canvas.drawCircle(Offset(left + 3, y), 2.6, Paint()..color = amber);
    const x = left + 16;
    _text(
      canvas,
      state.typed,
      Offset(x, y),
      size: 15,
      color: ink,
      maxWidth: size.width - left - 40,
    );
    if (state.caret) {
      final dx = state.typed.isEmpty ? 0.0 : _textWidth(state.typed, 15, FontWeight.w400);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x + dx + 1.5, y - 10, 2, 20),
          const Radius.circular(1),
        ),
        Paint()..color = amber,
      );
    }
  }
}

/// The bar above a page: the lights, the arrows and the address.
void _browserBar(Canvas canvas, Size size, DemoWords w, bool active, String url) {
  const bar = 44.0;
  canvas
    ..drawRect(Rect.fromLTWH(0, 0, size.width, bar), Paint()..color = const Color(0xFFEEF1F6))
    ..drawRect(Rect.fromLTWH(0, bar - 1, size.width, 1), Paint()..color = const Color(0xFFDCE1EA));
  _trafficLights(canvas, bar / 2, active);
  final arrow = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.8
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = const Color(0xFF8A93A6);
  canvas
    ..drawPath(
      Path()
        ..moveTo(106, bar / 2 - 6)
        ..lineTo(100, bar / 2)
        ..lineTo(106, bar / 2 + 6),
      arrow,
    )
    ..drawPath(
      Path()
        ..moveTo(128, bar / 2 - 6)
        ..lineTo(134, bar / 2)
        ..lineTo(128, bar / 2 + 6),
      arrow..color = const Color(0xFFBBC2D0),
    )
    ..drawArc(
      Rect.fromCenter(center: const Offset(160, bar / 2), width: 13, height: 13),
      0.6,
      5.0,
      false,
      arrow..color = const Color(0xFF8A93A6),
    );
  final pill = RRect.fromRectAndRadius(
    Rect.fromLTRB(186, 9, size.width - 22, bar - 9),
    const Radius.circular(13),
  );
  canvas.drawRRect(pill, Paint()..color = Colors.white);
  canvas.drawRRect(
    pill,
    Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0xFFDCE1EA),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(205, bar / 2 + 1), width: 9, height: 7),
      const Radius.circular(1.5),
    ),
    Paint()..color = const Color(0xFF8A93A6),
  );
  _text(
    canvas,
    url,
    const Offset(222, bar / 2),
    size: 12,
    color: const Color(0xFF55607A),
    maxWidth: pill.width - 50,
  );
}

void _roadmapWindow(Canvas canvas, Size size, DemoWords w, bool active) {
  const bar = 44.0;
  _browserBar(canvas, size, w, active, w.roadmapUrl);
  // The page.
  canvas.drawRect(
    Rect.fromLTWH(0, bar, size.width, size.height - bar),
    Paint()..color = const Color(0xFFFBFCFE),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, bar, size.width, 74),
    Paint()
      ..shader = ui.Gradient.linear(
        const Offset(0, bar),
        Offset(size.width, bar + 74),
        const [Color(0xFFE9F0FF), Color(0xFFF1EAFE)],
      ),
  );
  _text(
    canvas,
    w.roadmapHeading,
    const Offset(28, bar + 28),
    size: 26,
    color: const Color(0xFF1B2A55),
    weight: FontWeight.w700,
    maxWidth: size.width - 56,
  );
  _text(
    canvas,
    w.roadmapSub,
    const Offset(28, bar + 55),
    size: 13,
    color: const Color(0xFF66719A),
    maxWidth: size.width - 56,
  );
  const colors = [Color(0xFF3B6FD6), Color(0xFF1FA58A), Color(0xFF8A5CE0)];
  const progress = [0.82, 0.46, 0.12];
  const gap = 14.0;
  final cardW = (size.width - 56 - gap * 2) / 3;
  final names = w.roadmapCards;
  for (var i = 0; i < 3; i++) {
    final rect = Rect.fromLTWH(28 + i * (cardW + gap), bar + 94, cardW, 150);
    final card = RRect.fromRectAndRadius(rect, const Radius.circular(10));
    canvas
      ..drawRRect(
        card.shift(const Offset(0, 2)),
        Paint()
          ..color = const Color(0x14102060)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawRRect(card, Paint()..color = Colors.white)
      ..drawRRect(
        card,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0xFFE3E8F3),
      )
      ..drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(rect.left, rect.top, rect.width, 6),
          topLeft: const Radius.circular(10),
          topRight: const Radius.circular(10),
        ),
        Paint()..color = colors[i],
      );
    final chip = Rect.fromLTWH(rect.left + 14, rect.top + 20, 30, 18);
    canvas.drawRRect(
      RRect.fromRectAndRadius(chip, const Radius.circular(9)),
      Paint()..color = colors[i].withValues(alpha: 0.14),
    );
    _text(
      canvas,
      'Q${i + 1}',
      chip.center,
      size: 11,
      color: colors[i],
      weight: FontWeight.w700,
      center: true,
    );
    _text(
      canvas,
      names[i],
      Offset(rect.left + 14, rect.top + 60),
      size: 15,
      color: const Color(0xFF1B2A55),
      weight: FontWeight.w600,
      maxWidth: rect.width - 28,
    );
    for (var k = 0; k < 2; k++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left + 14,
            rect.top + 82 + k * 14,
            (rect.width - 28) * (k == 0 ? 0.9 : 0.62),
            6,
          ),
          const Radius.circular(3),
        ),
        Paint()..color = const Color(0xFFE9EDF6),
      );
    }
    final track = Rect.fromLTWH(rect.left + 14, rect.bottom - 26, rect.width - 28, 7);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(track, const Radius.circular(3.5)),
        Paint()..color = const Color(0xFFE9EDF6),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(track.left, track.top, track.width * progress[i], track.height),
          const Radius.circular(3.5),
        ),
        Paint()..color = colors[i],
      );
  }
}

void _calendarWindow(Canvas canvas, Size size, DemoWords w, bool active) {
  const bar = 44.0;
  _browserBar(canvas, size, w, active, w.calendarUrl);
  canvas.drawRect(
    Rect.fromLTWH(0, bar, size.width, size.height - bar),
    Paint()..color = const Color(0xFFFFFDF9),
  );
  _text(
    canvas,
    w.calendarHeading,
    const Offset(26, bar + 28),
    size: 20,
    color: const Color(0xFF3A2A1E),
    weight: FontWeight.w700,
    maxWidth: size.width - 52,
  );
  const left = 26.0;
  final cellW = (size.width - left * 2) / 7;
  const cellH = 50.0;
  const top = bar + 64.0;
  final days = w.weekdays;
  for (var i = 0; i < 7; i++) {
    _text(
      canvas,
      days[i],
      Offset(left + i * cellW + cellW / 2, top),
      size: 11,
      color: const Color(0xFF9A8B7C),
      weight: FontWeight.w600,
      center: true,
    );
  }
  const events = {
    4: Color(0xFF3B6FD6),
    8: Color(0xFFF2A91E),
    11: Color(0xFF1FA58A),
    16: Color(0xFFE5566D),
  };
  final names = w.calendarEvents;
  var event = 0;
  for (var row = 0; row < 4; row++) {
    for (var col = 0; col < 7; col++) {
      final index = row * 7 + col;
      final rect = Rect.fromLTWH(left + col * cellW, top + 14 + row * cellH, cellW, cellH);
      canvas.drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0xFFEFE8DD),
      );
      _text(
        canvas,
        '${index + 3}',
        rect.topLeft + const Offset(7, 11),
        size: 11,
        color: const Color(0xFF8B7C6D),
      );
      final color = events[index];
      if (color != null) {
        final chip = Rect.fromLTWH(rect.left + 4, rect.top + 22, rect.width - 8, 18);
        canvas.drawRRect(
          RRect.fromRectAndRadius(chip, const Radius.circular(4)),
          Paint()..color = color.withValues(alpha: 0.18),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(chip.left, chip.top, 3, chip.height),
            const Radius.circular(1.5),
          ),
          Paint()..color = color,
        );
        _text(
          canvas,
          names[event++ % names.length],
          chip.center + const Offset(2, 0),
          size: 10,
          color: const Color(0xFF3A2A1E),
          weight: FontWeight.w600,
          center: true,
          maxWidth: chip.width - 10,
        );
      }
    }
  }
}

// ---------------------------------------------------------------------------------
// The Mac

/// The size of the Mac's screen, in points: the 1440 x 900 display of the demonstration.
const kMacScreen = Size(1440, 900);

/// A window of the Mac and where it stands, in points on the Mac's own plane: its screen
/// is the rectangle from the origin; the stage lies below it.
class DemoPlaced {
  const DemoPlaced(this.page, this.rect, {required this.active});

  final DemoPage page;
  final Rect rect;
  final bool active;
}

/// What the Mac shows: where its windows are, and what is typed in the notes.
class DemoMacScene {
  DemoMacScene(this.words);

  final DemoWords words;

  /// The wallpaper, drawn once: the soft lights on it are slow to draw.
  late final ui.Image wallpaper = _drawWallpaper();

  ui.Image _drawWallpaper() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(kDemoPixelsPerPoint.toDouble());
    _paintWallpaper(canvas);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (kMacScreen.width * kDemoPixelsPerPoint).round(),
      (kMacScreen.height * kDemoPixelsPerPoint).round(),
    );
    picture.dispose();
    return image;
  }

  void dispose() => wallpaper.dispose();

  /// The time on the clock of the recording, in seconds.
  double seconds = 0;

  /// The text typed into the notes, and whether the person is in it.
  String typed = '';
  bool editing = false;

  /// Where each window is.
  final rects = <DemoPage, Rect>{
    DemoPage.notes: const Rect.fromLTWH(84, 96, 470, 330),
    DemoPage.roadmap: const Rect.fromLTWH(640, 150, 560, 330),
    DemoPage.calendar: const Rect.fromLTWH(310, 440, 520, 340),
  };

  /// The window the keyboard of the Mac goes to.
  DemoPage active = DemoPage.roadmap;

  /// The caret is on (it blinks).
  bool get caret => ((seconds * 1.9).floor()).isEven;

  DemoNotesState get notes => DemoNotesState(typed: typed, editing: editing, caret: caret);

  /// Types the next character of what the person writes.
  void typeNext() {
    final line = words.typedLine;
    if (typed.length < line.length) typed = line.substring(0, typed.length + 1);
  }

  /// Back to front.
  List<DemoPlaced> get windows => [
    for (final page in [DemoPage.calendar, DemoPage.notes, DemoPage.roadmap])
      DemoPlaced(page, rects[page]!, active: page == active),
  ];

  /// The picture of one window, at [kDemoPixelsPerPoint]: the window on black, which is
  /// how the pretend host sends a window of the Mac.
  ui.Image windowPicture(DemoPage page, {double pixelsPerPoint = 2}) {
    final size = page.size;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(Offset.zero & (size * pixelsPerPoint), Paint()..color = Colors.black)
      ..scale(pixelsPerPoint);
    paintDemoWindow(canvas, page, words, active: page == active, notes: notes);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (size.width * pixelsPerPoint).round(),
      (size.height * pixelsPerPoint).round(),
    );
    picture.dispose();
    return image;
  }

  /// The picture of the Mac's screen: what the session shows.
  ui.Image screenPicture({double pixelsPerPoint = 2}) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(pixelsPerPoint);
    paintMacScreen(canvas, this);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      (kMacScreen.width * pixelsPerPoint).round(),
      (kMacScreen.height * pixelsPerPoint).round(),
    );
    picture.dispose();
    return image;
  }
}

/// Draws a window of the Mac with the shadow a window of a Mac has.
void paintMacWindow(Canvas canvas, DemoPlaced placed, DemoMacScene scene) {
  final rect = placed.rect;
  final shape = RRect.fromRectAndRadius(rect, const Radius.circular(kDemoCorner));
  canvas
    ..drawRRect(
      shape.shift(Offset(0, placed.active ? 14 : 8)),
      Paint()
        ..color = Color(placed.active ? 0x59101830 : 0x33101830)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, placed.active ? 22 : 14),
    )
    ..save()
    ..translate(rect.left, rect.top);
  paintDemoWindow(canvas, placed.page, scene.words, active: placed.active, notes: scene.notes);
  canvas.restore();
}

/// The wallpaper of the Mac, with soft lights on it.
void _paintWallpaper(Canvas canvas) {
  const size = kMacScreen;
  final screen = Offset.zero & size;
  canvas.drawRect(
    screen,
    Paint()
      ..shader = ui.Gradient.linear(
        screen.topLeft,
        screen.bottomRight,
        const [
          Color(0xFFFFC9A8),
          Color(0xFFF59AB4),
          Color(0xFF9C86E6),
        ],
        const [0, 0.5, 1],
      ),
  );
  canvas
    ..drawCircle(
      Offset(size.width * 0.18, size.height * 0.12),
      size.height * 0.5,
      Paint()
        ..color = const Color(0x55FFE9A8)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * 0.22),
    )
    ..drawCircle(
      Offset(size.width * 0.92, size.height * 0.95),
      size.height * 0.55,
      Paint()
        ..color = const Color(0x667B6CF0)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * 0.24),
    );
}

/// The wallpaper, the menu bar and the dock of the Mac, without windows.
void paintMacBackdrop(Canvas canvas, DemoMacScene scene) {
  final w = scene.words;
  const size = kMacScreen;
  canvas.drawImageRect(
    scene.wallpaper,
    Offset.zero & Size(scene.wallpaper.width.toDouble(), scene.wallpaper.height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );
  // The menu bar.
  const bar = 30.0;
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 1440, bar),
    Paint()..color = const Color(0x66FFFFFF),
  );
  canvas.drawCircle(const Offset(24, bar / 2), 6, Paint()..color = const Color(0xFF2A2230));
  final front = switch (scene.active) {
    DemoPage.notes => w.notesApp,
    DemoPage.roadmap => w.browserApp,
    DemoPage.calendar => w.calendarApp,
  };
  _text(
    canvas,
    front,
    const Offset(46, bar / 2),
    size: 14,
    color: const Color(0xFF2A2230),
    weight: FontWeight.w700,
  );
  var x = 46 + _textWidth(front, 14, FontWeight.w700) + 22;
  for (final item in [w.menuFile, w.menuEdit, w.menuView, w.menuWindow]) {
    _text(canvas, item, Offset(x, bar / 2), size: 14, color: const Color(0xFF2A2230));
    x += _textWidth(item, 14, FontWeight.w400) + 22;
  }
  _text(
    canvas,
    w.clock,
    const Offset(1416, bar / 2),
    size: 14,
    color: const Color(0xFF2A2230),
    right: true,
  );
  // The dock.
  const icon = 64.0;
  const gap = 14.0;
  const kinds = [
    (DemoIconKind.notes, null),
    (DemoIconKind.browser, null),
    (DemoIconKind.other, Color(0xFF6EC6A5)),
    (DemoIconKind.other, Color(0xFFF08A6B)),
    (DemoIconKind.other, Color(0xFF8E7CE8)),
    (DemoIconKind.other, Color(0xFF5BA9E8)),
    (DemoIconKind.other, Color(0xFFC7CCD8)),
  ];
  final width = kinds.length * icon + (kinds.length - 1) * gap + 28;
  final dock = RRect.fromRectAndRadius(
    Rect.fromLTWH((size.width - width) / 2, size.height - icon - 30, width, icon + 20),
    const Radius.circular(24),
  );
  canvas
    ..drawRRect(dock, Paint()..color = const Color(0x55FFFFFF))
    ..drawRRect(
      dock,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x88FFFFFF),
    );
  for (var i = 0; i < kinds.length; i++) {
    final rect = Rect.fromLTWH(dock.left + 14 + i * (icon + gap), dock.top + 10, icon, icon);
    paintDemoIcon(canvas, rect, kinds[i].$1, tint: kinds[i].$2);
    if (i < 2) {
      canvas.drawCircle(
        Offset(rect.center.dx, dock.bottom - 5),
        2.6,
        Paint()..color = const Color(0xCC2A2230),
      );
    }
  }
}

/// The Mac's screen as the session shows it: the backdrop and the windows on it.
void paintMacScreen(Canvas canvas, DemoMacScene scene) {
  canvas
    ..save()
    ..clipRect(Offset.zero & kMacScreen);
  paintMacBackdrop(canvas, scene);
  for (final placed in scene.windows) {
    if (placed.rect.overlaps(Offset.zero & kMacScreen)) paintMacWindow(canvas, placed, scene);
  }
  canvas.restore();
}

// ---------------------------------------------------------------------------------
// The session

/// The pretend host of the scene: a Mac that has the apps of the demonstration and sends
/// the pictures drawn above. The windows of an app have no picture until the script says
/// the first frame has come, as it is with a real host; keys typed into the notes appear
/// in them.
class RemoteAppMac extends MockRemoteSession {
  RemoteAppMac({
    required super.options,
    required this.scene,
    required this.catalogs,
    super.sessionId = 'remote-app-demo',
    super.peerId = 'm12345678',
    super.peerName = 'Design MacBook',
    super.viewerName = 'You',
  }) : super(peerPlatform: DevicePlatform.macos);

  final DemoMacScene scene;

  /// The windows each app offers when it is chosen, by the app's ID.
  final Map<int, AppViewWindowCatalog> catalogs;

  /// What the controller asked of the host, in order: the app and the choice.
  final started = <(int, AppViewWindowSelection)>[];

  final _released = <int>{};
  final _windowFrames = <int, StreamController<ui.Image>>{};
  final _windowLatest = <int, ui.Image>{};
  final _windowOlder = <int, ui.Image>{};
  final _windowKey = <int, Object>{};
  final _screenFrames = StreamController<ui.Image>.broadcast();
  ui.Image? _screenLatest;
  ui.Image? _screenOlder;

  /// The first frame of the window [windowId] has come.
  void showPicture(int windowId) => _released.add(windowId);

  AppViewWindow? _windowOfStream(int stream) {
    for (final list in appViewWindowLists.values) {
      for (final window in list.windows) {
        if (window.streamId == stream && window.isTopLevel) return window;
      }
    }
    return null;
  }

  bool _isScreen(int id) => id == 1 || id == 2;

  /// Draws the pictures that changed, and sends them.
  @override
  void debugRenderFrame() {
    final screen = scene.screenPicture();
    _screenOlder?.dispose();
    _screenOlder = _screenLatest;
    _screenLatest = screen;
    if (!_screenFrames.isClosed) _screenFrames.add(screen);
    for (final list in appViewWindowLists.values.toList()) {
      for (final window in list.windows) {
        final stream = window.streamId;
        final page = DemoPage.ofWindow(window.windowId);
        if (stream == null || page == null || !_released.contains(window.windowId)) continue;
        final key = (page == DemoPage.notes ? scene.notes : null, scene.active == page);
        if (_windowKey[stream] == key && _windowLatest.containsKey(stream)) continue;
        _windowKey[stream] = key;
        final image = scene.windowPicture(page);
        _windowOlder.remove(stream)?.dispose();
        final previous = _windowLatest[stream];
        if (previous != null) _windowOlder[stream] = previous;
        _windowLatest[stream] = image;
        _windowController(stream).add(image);
      }
    }
  }

  StreamController<ui.Image> _windowController(int stream) =>
      _windowFrames.putIfAbsent(stream, StreamController<ui.Image>.broadcast);

  @override
  ui.Image? get latestFrame => _screenLatest ??= scene.screenPicture();

  @override
  Stream<ui.Image>? get frames => _screenFrames.stream;

  @override
  ui.Image? latestFrameForDisplay(int displayId) {
    if (_isScreen(displayId)) return latestFrame;
    final window = _windowOfStream(displayId);
    if (window == null) return super.latestFrameForDisplay(displayId);
    return _released.contains(window.windowId) ? _windowLatest[displayId] : null;
  }

  @override
  Stream<ui.Image>? framesForDisplay(int displayId) {
    if (_isScreen(displayId)) return _screenFrames.stream;
    if (_windowOfStream(displayId) == null) return super.framesForDisplay(displayId);
    return _windowController(displayId).stream;
  }

  @override
  void sendKey(int hidUsage, bool down, {String? character}) {
    super.sendKey(hidUsage, down, character: character);
    if (down && scene.editing && scene.active == DemoPage.notes) scene.typeNext();
  }

  @override
  AppViewState get appViewState {
    final s = super.appViewState;
    final display = s.display;
    return AppViewState(
      supported: s.supported,
      windowsSupported: s.windowsSupported,
      windowChoiceSupported: true,
      quitApplicationSupported: s.quitApplicationSupported,
      multiSupported: s.multiSupported,
      views: s.views,
      windowCatalogs: {
        for (final entry in s.views.entries)
          if (entry.value.display case final shown?) shown.appViewId: _catalogOfName(shown.appName),
        if (display != null && s.views.isEmpty) display.appViewId: _catalogOfName(display.appName),
      },
      available: s.available,
      display: display,
      unavailableCode: s.unavailableCode,
      failureCode: s.failureCode,
      occupantParticipantId: s.occupantParticipantId,
      takenOverByParticipantId: s.takenOverByParticipantId,
      endReason: s.endReason,
      keyMapping: s.keyMapping,
      notice: s.notice,
    );
  }

  AppViewWindowCatalog _catalogOfName(String name) {
    for (final app in options.appView.apps ?? const <WorkspaceApp>[]) {
      if (app.name == name) return catalogs[app.id] ?? const AppViewWindowCatalog();
    }
    return const AppViewWindowCatalog();
  }

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) async =>
      catalogs[appId] ?? const AppViewWindowCatalog();

  @override
  Future<AppViewDisplay> startAppViewSelected(
    int appId,
    MatchWindowSize size,
    AppViewWindowSelection selection, {
    bool seamless = false,
    bool takeOver = false,
  }) {
    started.add((appId, selection));
    return startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<void> openAppViewWindows(int appViewId, AppViewWindowSelection selection) async {}

  @override
  Future<void> close() async {
    await super.close();
    for (final controller in _windowFrames.values) {
      unawaited(controller.close());
    }
    unawaited(_screenFrames.close());
  }
}

/// Where a window of the app stands on the app's stage, for the list the host sends.
AppViewWindow demoHostWindow(
  DemoPage page,
  DemoWords words, {
  required Offset at,
  required bool active,
  int stream = 0,
}) {
  final size = page.size;
  return AppViewWindow(
    windowId: page.windowId,
    kind: AppViewWindowKind.normal,
    title: switch (page) {
      DemoPage.notes => words.notesTitle,
      DemoPage.roadmap => words.roadmapTitle,
      DemoPage.calendar => words.calendarTitle,
    },
    widthPx: (size.width * kDemoPixelsPerPoint).round(),
    heightPx: (size.height * kDemoPixelsPerPoint).round(),
    widthPoints: size.width,
    heightPoints: size.height,
    xPoints: at.dx,
    yPoints: at.dy,
    active: active,
    cornerRadiusPoints: kDemoCorner,
    streamId: stream,
  );
}
