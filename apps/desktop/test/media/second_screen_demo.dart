import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'remote_app_demo.dart' show kDemoFont;

// What the screens of the second screen scene show: the desktop that the Mac and the tablet
// share (a wallpaper that goes on from the one to the other, a menu bar, and two windows of
// two apps that are nobody's product), drawn once as vector paths and used on both screens, so
// that a window that crosses the edge is one drawing, cut in two.
//
// The plane has the Mac's main screen at the origin, and the tablet's screen to the right of
// it with its top level with the main screen's: that is the layout the Mac makes when the
// second screen is put on the right.

/// The main screen of the Mac, in points.
const kMainScreen = Size(1440, 900);

/// The screen of the tablet, in points: 2560 x 1600 pixels at two pixels to the point.
const kTabletScreen = Size(1280, 800);

/// The top left of the tablet's screen on the plane the two screens share.
const kTabletAt = Offset(1440, 0);

/// The height of the menu bar of either screen.
const kMenuBarHeight = 28.0;

/// The window of the app on the Mac, on its main screen.
const kAppRect = Rect.fromLTWH(28, 52, 940, 700);

/// The reference window and where it stands on the main screen to begin with, and where it
/// comes to rest on the tablet.
const kReferenceSize = Size(436, 340);
const kReferenceAt = Offset(984, 84);
const kReferenceLanding = Offset(1440 + 422, 132);

/// The chat window, which stays where it is.
const kChatSize = Size(436, 370);
const kChatAt = Offset(984, 468);

const double kTitleBar = 38;

/// The save button in the title bar of the reference window, in the window's own points.
const Rect kSaveButton = Rect.fromLTWH(436 - 100, 7, 88, 24);

/// How far the contents of the reference window can be moved.
const double kReferenceScrollMax = 300;

/// The words of the scene, in the language of the recording.
class SecondWords {
  const SecondWords._(this.zh);

  static const chinese = SecondWords._(true);
  static const english = SecondWords._(false);

  final bool zh;

  String _t(String zhText, String enText) => zh ? zhText : enText;

  // The stage.
  String get macTitle => _t('书房的 Mac', 'Study Mac');
  String get macRole => _t('主机', 'Host');
  String get tabletTitle => _t('客厅平板', 'Living Room Tablet');
  String get tabletRole => _t('副屏', 'Second screen');

  // The lines at the bottom, in turn.
  String get sayReceive => _t(
    '平板上打开「接收投屏」，Mac 就能找到它',
    'Turn on Receive casts on the tablet and the Mac finds it',
  );
  String get sayPair => _t(
    '点「当副屏」，输入平板上的 6 位数字，选好方向',
    'Choose Use as screen, type the 6 digits and pick a side',
  );
  String get sayLive => _t('平板亮起，成了 Mac 多出来的一块屏', 'The tablet lights up as an extra screen');
  String get sayDrag => _t('把窗口拖过屏幕边缘，就到了平板上', 'Drag a window past the edge and it is there');
  String get sayTouch => _t('手指点按、双指滚动，直接在平板上操作', 'Tap and scroll with your fingers');
  String get sayReady => _t('Mac 已经有了一块平板副屏', 'The tablet is already a second screen');
  String get caption => _t('平板放在旁边，就是第二块屏', 'A tablet beside your Mac is a second screen');

  // The menu bar.
  String get kubeName => 'KubeDesk';
  List<String> get menus =>
      zh ? const ['文件', '编辑', '显示', '窗口'] : const ['File', 'Edit', 'View', 'Window'];
  String get clock => _t('周二 10:08', 'Tue 10:08');

  // The reference window.
  String get referenceTitle => _t('参考资料', 'References');
  String get save => _t('收藏', 'Save');
  String get saved => _t('已收藏', 'Saved');
  String get referenceHeading => _t('客厅改造灵感', 'Living room ideas');
  String get referenceSub => _t('6 张图 · 周六前选定', '6 pictures · pick by Saturday');
  List<String> get tiles => zh
      ? const ['原木书架', '暖光落地灯', '绿植角', '窄边茶几', '亚麻窗帘', '拼色地毯']
      : const [
          'Oak shelving',
          'Warm floor lamp',
          'Plant corner',
          'Slim coffee table',
          'Linen curtains',
          'Patchwork rug',
        ];

  // The chat window.
  String get chatTitle => _t('聊天', 'Chat');
  String get chatName => _t('林悦', 'Mia Chen');
  List<String> get chatLines => zh
      ? const ['周六去挑家具，参考图你看了吗？', '在看了，等下把窗口拖到平板上细看', '好，客厅那块屏刚好够大']
      : const [
          'Furniture shopping on Saturday. Did you see the references?',
          'Looking now. I will drag the window onto the tablet',
          'Good, the living room screen is big enough',
        ];
  String get chatHint => _t('输入消息', 'Message');
}

// ---------------------------------------------------------------------------------
// Text

final _texts = <String, TextPainter>{};

TextPainter _painter(
  String text,
  double size,
  Color color,
  FontWeight weight,
  double? maxWidth,
  int maxLines,
  TextAlign align,
) => _texts.putIfAbsent(
  '$text|$size|${color.toARGB32()}|${weight.value}|$maxWidth|$maxLines|$align',
  () => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: kDemoFont,
        fontSize: size,
        color: color,
        fontWeight: weight,
        height: 1.3,
        decoration: TextDecoration.none,
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: align,
    maxLines: maxLines,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth ?? double.infinity),
);

/// Draws [text] with its top left at [at]. A [maxWidth] wraps it (up to [maxLines]).
Size _text(
  Canvas canvas,
  String text,
  Offset at, {
  required double size,
  required Color color,
  FontWeight weight = FontWeight.w400,
  double? maxWidth,
  int maxLines = 1,
  TextAlign align = TextAlign.left,
}) {
  final painter = _painter(text, size, color, weight, maxWidth, maxLines, align);
  painter.paint(canvas, at);
  return painter.size;
}

/// Draws [text] with its middle at [at].
void _textCentered(
  Canvas canvas,
  String text,
  Offset at, {
  required double size,
  required Color color,
  FontWeight weight = FontWeight.w400,
}) {
  final painter = _painter(text, size, color, weight, null, 1, TextAlign.left);
  painter.paint(canvas, at - Offset(painter.width / 2, painter.height / 2));
}

double _width(String text, double size, FontWeight weight) =>
    _painter(text, size, Colors.black, weight, null, 1, TextAlign.left).width;

// ---------------------------------------------------------------------------------
// The wallpaper and the menu bar

/// The wallpaper of the whole plane: dusk over a few rolling hills, with a low sun on the
/// tablet's side. It is nobody's picture, and it goes on from one screen to the other.
void paintWallpaper(Canvas canvas) {
  const width = 2720.0;
  const height = 900.0;
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, width, height),
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        const Offset(width * 0.78, height),
        const [Color(0xFF243B8F), Color(0xFF6451C6), Color(0xFFF08FA8)],
        const [0, 0.56, 1],
      ),
  );
  const sun = Offset(1700, 300);
  canvas
    ..drawCircle(
      sun,
      560,
      Paint()..shader = ui.Gradient.radial(sun, 560, const [Color(0xB3FFD3A1), Color(0x00FFD3A1)]),
    )
    ..drawCircle(sun, 84, Paint()..color = const Color(0xFFFFE7C2));
  void hills(double base, double amp, double wave, double phase, Color top, Color bottom) {
    final path = Path()..moveTo(0, height);
    for (var x = 0.0; x <= width; x += 16) {
      final y =
          base +
          amp * math.sin(x / wave * 2 * math.pi + phase) +
          amp * 0.4 * math.sin(x / (wave * 0.43) * 2 * math.pi + phase * 1.7);
      path.lineTo(x, y);
    }
    path
      ..lineTo(width, height)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, base - amp), const Offset(0, height), [
          top,
          bottom,
        ]),
    );
  }

  hills(560, 44, 980, 0.6, const Color(0xFF7F63C9), const Color(0xFF5841A8));
  hills(660, 40, 760, 2.1, const Color(0xFF5C4BB0), const Color(0xFF3C3188));
  hills(770, 34, 620, 4.0, const Color(0xFF3F3590), const Color(0xFF281F66));
}

const _barInk = Color(0xFF1D1B2E);

/// The menu bar of a screen: the front app and its menus; the screen that has the clock shows
/// the clock and a few status marks as well.
void paintMenuBar(
  Canvas canvas,
  double width,
  SecondWords w, {
  required String app,
  required bool status,
}) {
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width, kMenuBarHeight),
    Paint()..color = const Color(0xB8FFFFFF),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, kMenuBarHeight - 1, width, 1),
    Paint()..color = const Color(0x1F1D1B2E),
  );
  // A mark that stands for the system menu: four small squares.
  for (var i = 0; i < 4; i++) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(14 + (i % 2) * 7.5, 8 + (i ~/ 2) * 7.5, 6, 6),
        const Radius.circular(1.6),
      ),
      Paint()..color = _barInk,
    );
  }
  _text(
    canvas,
    app,
    const Offset(44, 5),
    size: 14,
    color: _barInk,
    weight: FontWeight.w700,
  );
  var x = 44 + _width(app, 14, FontWeight.w700) + 24;
  for (final item in w.menus) {
    _text(canvas, item, Offset(x, 5), size: 14, color: _barInk);
    x += _width(item, 14, FontWeight.w400) + 22;
  }
  if (!status) return;
  final clock = _painter(w.clock, 14, _barInk, FontWeight.w400, null, 1, TextAlign.left);
  clock.paint(canvas, Offset(width - 18 - clock.width, 5));
  // The battery.
  final battery = Rect.fromLTWH(width - 18 - clock.width - 46, 9.5, 24, 11);
  canvas
    ..drawRRect(
      RRect.fromRectAndRadius(battery, const Radius.circular(3)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = _barInk,
    )
    ..drawRRect(
      RRect.fromRectAndRadius(battery.deflate(2.6), const Radius.circular(1.2)),
      Paint()..color = _barInk,
    )
    ..drawRect(Rect.fromLTWH(battery.right + 1.4, 12.5, 2, 5), Paint()..color = _barInk);
  // The network: three arcs over a dot.
  final c = Offset(width - 18 - clock.width - 82, 19);
  final arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 1.8
    ..color = _barInk;
  for (var i = 1; i <= 3; i++) {
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: i * 4.2),
      -math.pi * 0.8,
      math.pi * 0.6,
      false,
      arc,
    );
  }
  canvas.drawCircle(c, 1.6, Paint()..color = _barInk);
}

// ---------------------------------------------------------------------------------
// Windows

const _line = Color(0xFFE4E5EA);
const _ink = Color(0xFF23222B);
const _soft = Color(0xFF8B8C97);
const _amber = Color(0xFFF2A91E);

void _shadow(Canvas canvas, Rect rect, {required bool active, required bool lifted}) {
  final shape = RRect.fromRectAndRadius(rect, const Radius.circular(12));
  canvas.drawRRect(
    shape.shift(Offset(0, lifted ? 22 : (active ? 14 : 8))),
    Paint()
      ..color = Color(lifted ? 0x66101830 : (active ? 0x4D101830 : 0x30101830))
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, lifted ? 30 : (active ? 22 : 14)),
  );
}

void _dots(Canvas canvas, bool active) {
  for (var i = 0; i < 3; i++) {
    canvas.drawCircle(
      Offset(19 + i * 18.0, kTitleBar / 2),
      5.6,
      Paint()..color = active ? const Color(0xFFB8BBC6) : const Color(0xFFD9DBE2),
    );
  }
}

Path _star(Offset center, double radius) {
  final path = Path();
  for (var i = 0; i < 10; i++) {
    final r = i.isEven ? radius : radius * 0.46;
    final a = -math.pi / 2 + i * math.pi / 5;
    final point = center + Offset(math.cos(a), math.sin(a)) * r;
    if (i == 0) {
      path.moveTo(point.dx, point.dy);
    } else {
      path.lineTo(point.dx, point.dy);
    }
  }
  return path..close();
}

/// What the reference window shows apart from its fixed content.
class ReferenceState {
  const ReferenceState({
    this.scroll = 0,
    this.saved = false,
    this.pop = 0,
    this.active = true,
    this.lifted = false,
    this.bar = 0,
  });

  /// How far the content is moved up, in points.
  final double scroll;
  final bool saved;

  /// The button grows for a moment as it is pressed: 0 at rest, 1 at the most.
  final double pop;
  final bool active;

  /// The window is held and moved: its shadow is deeper.
  final bool lifted;

  /// The strength of the scroll bar, which shows while the content moves.
  final double bar;
}

/// The reference window at the origin: a board of pictures with a save button in the title bar.
void paintReference(Canvas canvas, SecondWords w, ReferenceState s) {
  const size = kReferenceSize;
  _shadow(canvas, Offset.zero & size, active: s.active, lifted: s.lifted);
  final shape = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
  canvas
    ..save()
    ..clipRRect(shape, doAntiAlias: true)
    ..drawRect(Offset.zero & size, Paint()..color = Colors.white);
  // The content, under the title bar.
  canvas
    ..save()
    ..clipRect(Rect.fromLTWH(0, kTitleBar, size.width, size.height - kTitleBar))
    ..translate(0, kTitleBar - s.scroll);
  _text(
    canvas,
    w.referenceHeading,
    const Offset(20, 14),
    size: 19,
    color: _ink,
    weight: FontWeight.w700,
  );
  _text(canvas, w.referenceSub, const Offset(20, 44), size: 12.5, color: _soft);
  final names = w.tiles;
  for (var i = 0; i < names.length; i++) {
    final left = 20.0 + (i % 2) * 206;
    final top = 80.0 + (i ~/ 2) * 172;
    final tile = Rect.fromLTWH(left, top, 190, 128);
    _tile(canvas, tile, i);
    _text(
      canvas,
      names[i],
      Offset(left + 2, top + 136),
      size: 13,
      color: _ink,
      weight: FontWeight.w600,
      maxWidth: 186,
    );
  }
  canvas.restore();
  // The scroll bar.
  if (s.bar > 0) {
    final view = size.height - kTitleBar;
    final track = view - 12;
    final thumb = track * view / (view + kReferenceScrollMax);
    final top = kTitleBar + 6 + (track - thumb) * (s.scroll / kReferenceScrollMax).clamp(0.0, 1.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width - 8, top, 4, thumb),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFF23222B).withValues(alpha: 0.34 * s.bar),
    );
  }
  // The title bar.
  canvas
    ..drawRect(
      const Rect.fromLTWH(0, 0, 436, kTitleBar),
      Paint()..color = const Color(0xFFF5F5F7),
    )
    ..drawRect(const Rect.fromLTWH(0, kTitleBar - 1, 436, 1), Paint()..color = _line);
  _dots(canvas, s.active);
  _textCentered(
    canvas,
    w.referenceTitle,
    Offset(size.width / 2 - 24, kTitleBar / 2),
    size: 13,
    color: s.active ? _ink : _soft,
    weight: FontWeight.w600,
  );
  // The save button.
  final grow = 1 + 0.1 * math.sin(s.pop.clamp(0.0, 1.0) * math.pi);
  final button = Rect.fromCenter(
    center: kSaveButton.center,
    width: kSaveButton.width * grow,
    height: kSaveButton.height * grow,
  );
  final pill = RRect.fromRectAndRadius(button, Radius.circular(button.height / 2));
  canvas
    ..drawRRect(pill, Paint()..color = s.saved ? const Color(0xFFFFF1D1) : Colors.white)
    ..drawRRect(
      pill,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..color = s.saved ? _amber : const Color(0xFFCDD0D9),
    );
  final star = _star(Offset(button.left + 17, button.center.dy), 7.4);
  if (s.saved) {
    canvas.drawPath(star, Paint()..color = _amber);
  } else {
    canvas.drawPath(
      star,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 1.5
        ..color = _soft,
    );
  }
  _textCentered(
    canvas,
    s.saved ? w.saved : w.save,
    Offset(button.left + 17 + 9 + (button.width - 17 - 9) / 2 - 2, button.center.dy),
    size: 12.5,
    color: s.saved ? const Color(0xFF8A5200) : const Color(0xFF4A4C58),
    weight: FontWeight.w600,
  );
  canvas.restore();
  canvas.drawRRect(
    shape.deflate(0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x24000000),
  );
}

/// A small picture for one idea of the board: plain shapes on a colour.
void _tile(Canvas canvas, Rect rect, int index) {
  final shape = RRect.fromRectAndRadius(rect, const Radius.circular(10));
  canvas
    ..save()
    ..clipRRect(shape, doAntiAlias: true);
  final paint = Paint();
  switch (index) {
    case 0:
      // Open shelves with books.
      canvas.drawRect(
        rect,
        paint
          ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, const [
            Color(0xFFF6E9D6),
            Color(0xFFE8CFAE),
          ]),
      );
      paint.shader = null;
      const books = [
        [Color(0xFF3F6BB5), 0.5, 22.0],
        [Color(0xFFE2874D), 0.7, 16.0],
        [Color(0xFF5FA67A), 0.6, 20.0],
        [Color(0xFFC95B6B), 0.46, 14.0],
        [Color(0xFF8E7CE8), 0.66, 18.0],
      ];
      for (var shelf = 0; shelf < 3; shelf++) {
        final y = rect.top + 40 + shelf * 38.0;
        var x = rect.left + 22 + (shelf.isOdd ? 34 : 0);
        for (final book in books) {
          final h = 28.0 * (book[1] as double) + 8;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y - h, book[2] as double, h),
              const Radius.circular(2),
            ),
            paint..color = book[0] as Color,
          );
          x += (book[2] as double) + 4;
        }
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(rect.left + 12, y, rect.width - 24, 5),
            const Radius.circular(2.5),
          ),
          paint..color = const Color(0xFFA9703F),
        );
      }
    case 1:
      // A floor lamp in the dusk.
      canvas.drawRect(
        rect,
        paint
          ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, const [
            Color(0xFF2E3A72),
            Color(0xFF5566AE),
          ]),
      );
      paint.shader = null;
      final top = Offset(rect.center.dx, rect.top + 40);
      canvas.drawCircle(
        top,
        70,
        paint..shader = ui.Gradient.radial(top, 70, const [Color(0x99FFD88A), Color(0x00FFD88A)]),
      );
      paint.shader = null;
      canvas
        ..drawRect(
          Rect.fromLTWH(rect.center.dx - 1.5, rect.top + 52, 3, 62),
          paint..color = const Color(0xFFD9DCEA),
        )
        ..drawOval(
          Rect.fromCenter(center: Offset(rect.center.dx, rect.bottom - 12), width: 44, height: 9),
          paint..color = const Color(0xFFD9DCEA),
        )
        ..drawPath(
          Path()
            ..moveTo(rect.center.dx - 20, rect.top + 52)
            ..lineTo(rect.center.dx - 10, rect.top + 26)
            ..lineTo(rect.center.dx + 10, rect.top + 26)
            ..lineTo(rect.center.dx + 20, rect.top + 52)
            ..close(),
          paint..color = const Color(0xFFFFD98A),
        );
    case 2:
      // A plant in a pot.
      canvas.drawRect(rect, paint..color = const Color(0xFFDCF1E4));
      final base = Offset(rect.center.dx, rect.bottom - 34);
      const leaves = [
        [-0.9, 52.0, Color(0xFF3F9A6B)],
        [-0.45, 62.0, Color(0xFF52B07F)],
        [0.0, 68.0, Color(0xFF3F9A6B)],
        [0.45, 60.0, Color(0xFF52B07F)],
        [0.9, 50.0, Color(0xFF3F9A6B)],
      ];
      for (final leaf in leaves) {
        final angle = leaf[0] as double;
        final length = leaf[1] as double;
        canvas
          ..save()
          ..translate(base.dx, base.dy)
          ..rotate(angle)
          ..drawOval(Rect.fromLTWH(-9, -length, 18, length), paint..color = leaf[2] as Color)
          ..restore();
      }
      canvas.drawPath(
        Path()
          ..moveTo(base.dx - 26, base.dy)
          ..lineTo(base.dx + 26, base.dy)
          ..lineTo(base.dx + 20, base.dy + 32)
          ..lineTo(base.dx - 20, base.dy + 32)
          ..close(),
        paint..color = const Color(0xFFD98A5F),
      );
    case 3:
      // A low table with a cup.
      canvas.drawRect(rect, paint..color = const Color(0xFFE3E9F4));
      final table = Rect.fromLTWH(rect.left + 36, rect.top + 54, rect.width - 72, 12);
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(table, const Radius.circular(5)),
          paint..color = const Color(0xFF8A6A4F),
        )
        ..drawRect(
          Rect.fromLTWH(table.left + 12, table.bottom, 5, 44),
          paint..color = const Color(0xFF3B3A44),
        )
        ..drawRect(Rect.fromLTWH(table.right - 17, table.bottom, 5, 44), paint)
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(table.center.dx - 7, table.top - 17, 14, 17),
            const Radius.circular(3),
          ),
          paint..color = Colors.white,
        );
    case 4:
      // Curtains at a window.
      canvas.drawRect(rect, paint..color = const Color(0xFFF4EEE4));
      canvas.drawRect(
        Rect.fromLTWH(rect.left + 58, rect.top + 18, rect.width - 116, rect.height - 36),
        paint..color = const Color(0xFFBFE0F5),
      );
      for (var i = 0; i < 6; i++) {
        final stripe = i.isEven ? const Color(0xFFE9DDC8) : const Color(0xFFD8C7AA);
        canvas
          ..drawRect(
            Rect.fromLTWH(rect.left + 14 + i * 7.0, rect.top, 7, rect.height),
            paint..color = stripe,
          )
          ..drawRect(
            Rect.fromLTWH(rect.right - 14 - (i + 1) * 7.0, rect.top, 7, rect.height),
            paint,
          );
      }
      canvas.drawRect(
        Rect.fromLTWH(rect.left, rect.top + 6, rect.width, 4),
        paint..color = const Color(0xFF8A6A4F),
      );
    default:
      // A rug of patches.
      canvas.drawRect(rect, paint..color = const Color(0xFFF6F1EA));
      const patches = [
        Color(0xFFE2874D),
        Color(0xFF3F6BB5),
        Color(0xFFF2C65A),
        Color(0xFF5FA67A),
        Color(0xFFC95B6B),
        Color(0xFF8E7CE8),
      ];
      final rug = Rect.fromLTWH(rect.left + 28, rect.top + 26, rect.width - 56, rect.height - 52);
      for (var row = 0; row < 3; row++) {
        for (var col = 0; col < 4; col++) {
          canvas.drawRect(
            Rect.fromLTWH(
              rug.left + col * rug.width / 4,
              rug.top + row * rug.height / 3,
              rug.width / 4 + 0.5,
              rug.height / 3 + 0.5,
            ),
            paint..color = patches[(row * 4 + col * 5) % patches.length],
          );
        }
      }
  }
  canvas.restore();
}

/// The chat window at the origin.
void paintChat(Canvas canvas, SecondWords w, {required bool active}) {
  const size = kChatSize;
  _shadow(canvas, Offset.zero & size, active: active, lifted: false);
  final shape = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
  canvas
    ..save()
    ..clipRRect(shape, doAntiAlias: true)
    ..drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFBFBFC))
    ..drawRect(const Rect.fromLTWH(0, 0, 436, kTitleBar), Paint()..color = const Color(0xFFF5F5F7))
    ..drawRect(const Rect.fromLTWH(0, kTitleBar - 1, 436, 1), Paint()..color = _line);
  _dots(canvas, active);
  _textCentered(
    canvas,
    w.chatTitle,
    Offset(size.width / 2, kTitleBar / 2),
    size: 13,
    color: active ? _ink : _soft,
    weight: FontWeight.w600,
  );
  // Who it is with.
  canvas.drawCircle(const Offset(34, 68), 15, Paint()..color = const Color(0xFF8E7CE8));
  _textCentered(
    canvas,
    w.chatName.substring(0, 1),
    const Offset(34, 68),
    size: 14,
    color: Colors.white,
    weight: FontWeight.w700,
  );
  _text(canvas, w.chatName, const Offset(58, 58), size: 14, color: _ink, weight: FontWeight.w700);
  canvas.drawRect(const Rect.fromLTWH(0, 94, 436, 1), Paint()..color = _line);
  // The messages.
  var y = 110.0;
  final lines = w.chatLines;
  for (var i = 0; i < lines.length; i++) {
    final mine = i == 1;
    final painter = _painter(
      lines[i],
      13.5,
      mine ? Colors.white : _ink,
      FontWeight.w400,
      272,
      3,
      TextAlign.left,
    );
    final bubble = Size(painter.width + 26, painter.height + 18);
    final left = mine ? size.width - 20 - bubble.width : 20.0;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, y, bubble.width, bubble.height),
        const Radius.circular(14),
      ),
      Paint()..color = mine ? const Color(0xFF4F6BFF) : const Color(0xFFEDEFF5),
    );
    painter.paint(canvas, Offset(left + 13, y + 9));
    y += bubble.height + 12;
  }
  // The box to write in.
  final input = Rect.fromLTWH(16, size.height - 56, size.width - 32 - 44, 36);
  canvas
    ..drawRRect(
      RRect.fromRectAndRadius(input, const Radius.circular(18)),
      Paint()..color = const Color(0xFFF0F1F5),
    )
    ..drawCircle(
      Offset(size.width - 38, size.height - 38),
      17,
      Paint()..color = const Color(0xFF4F6BFF),
    );
  _text(canvas, w.chatHint, Offset(input.left + 16, input.top + 9), size: 13, color: _soft);
  final send = Path()
    ..moveTo(size.width - 45, size.height - 45)
    ..lineTo(size.width - 31, size.height - 38)
    ..lineTo(size.width - 45, size.height - 31)
    ..lineTo(size.width - 42, size.height - 38)
    ..close();
  canvas
    ..drawPath(send, Paint()..color = Colors.white)
    ..restore();
  canvas.drawRRect(
    shape.deflate(0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x24000000),
  );
}
