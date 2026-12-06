import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// The display of the other computer in the scroll bar scenes.
const kScrollDisplay = Size(1920, 1080);

// A long page in a browser on the front desk computer, and a session that
// shows it and scrolls it when the phone sends scrolling. Everything on the
// page is made up for the demonstration.

const _ink = Color(0xFF1B2433);
const _muted = Color(0xFF667085);
const _line = Color(0xFFE3E8F0);
const _accent = Color(0xFF3F6BF5);
const _tint = Color(0xFFEEF3FF);

/// Browser chrome, in remote pixels.
const _tabsHeight = 46.0;
const _toolsHeight = 58.0;
const _taskbarHeight = 56.0;
const _chrome = _tabsHeight + _toolsHeight;

/// The part of the display the page shows.
const kPageViewport = Size(1920, 1080 - _chrome - _taskbarHeight);

/// Where on the page the content column stands.
const _columnLeft = 360.0;
const _columnWidth = 1200.0;

/// One language of the page.
class _Copy {
  const _Copy(this.zh, this.en);
  final String zh;
  final String en;
}

const _title = _Copy('发布会流程手册', 'Launch Run of Show');
const _tab = _Copy('发布会流程手册 - 文档', 'Launch Run of Show - Docs');
const _address = 'docs.example.com/launch/run-of-show';
const _meta = _Copy(
  '第 3 版  ·  11 月 24 日更新  ·  林悦 编辑',
  'Version 3  ·  Updated Nov 24  ·  Edited by Mia Chen',
);

const _contents = [
  _Copy('概览', 'Overview'),
  _Copy('时间安排', 'Schedule'),
  _Copy('演示脚本', 'Demo script'),
  _Copy('风险与预案', 'Risks and backups'),
  _Copy('场地与舞台', 'Venue and stage'),
  _Copy('预算', 'Budget'),
  _Copy('检查清单', 'Checklist'),
  _Copy('联系人', 'Contacts'),
];

const _overview = [
  _Copy(
    '这份手册把发布会当天的每一步写在一处：谁在什么时间做什么，用哪台设备，出了问题找谁。开场前一小时所有负责人需要再读一遍。',
    'This handbook keeps every step of the launch day in one place: who does what and when, on which device, and who to call when something goes wrong. Everyone in charge reads it again an hour before the doors open.',
  ),
  _Copy(
    '演示机放在后台，由前台电脑远程操作。主屏幕展示产品，侧屏展示字幕和倒计时。两块屏幕的画面都在彩排时确认过。',
    'The demo machine stands backstage and is operated remotely from the front desk. The main screen shows the product, the side screen shows captions and a countdown. Both were checked at the rehearsal.',
  ),
];

const _scheduleHead = [_Copy('时间', 'Time'), _Copy('环节', 'Segment'), _Copy('负责人', 'Owner')];
const _schedule = [
  ('08:30', _Copy('签到与入场', 'Check-in and seating'), _Copy('林悦', 'Mia Chen')),
  ('09:30', _Copy('开场与欢迎', 'Opening and welcome'), _Copy('林悦', 'Mia Chen')),
  ('09:45', _Copy('产品发布', 'Product reveal'), _Copy('周远', 'Leo Zhou')),
  ('10:15', _Copy('现场演示', 'Live demonstration'), _Copy('周远', 'Leo Zhou')),
  ('10:50', _Copy('茶歇与体验区', 'Break and hands-on area'), _Copy('林悦', 'Mia Chen')),
  ('11:20', _Copy('用户对话', 'Conversation with users'), _Copy('林悦', 'Mia Chen')),
  ('12:00', _Copy('合影与结束', 'Group photo and close'), _Copy('周远', 'Leo Zhou')),
];

const _venue = [
  _Copy(
    '主舞台宽 12 米，背景是一整面 LED 屏。演示机的画面通过采集卡接到屏幕上，延迟低于两帧。',
    'The main stage is 12 meters wide with one wall of LED screen behind it. The demo machine reaches the screen through a capture card, with less than two frames of delay.',
  ),
  _Copy(
    '签到区靠近入口，设两条队伍。体验区在大厅东侧，放六台平板和三部手机，每台旁边有一张操作卡片。',
    'The check-in desk is by the entrance, with two lines. The hands-on area is on the east side of the hall, with six tablets and three phones, each with a card that explains the steps.',
  ),
];
const _places = [
  _Copy('主舞台', 'Main stage'),
  _Copy('签到区', 'Check-in'),
  _Copy('体验区', 'Hands-on area'),
];

const _budgetTitle = _Copy('费用分配', 'Where the money goes');
const _budget = [
  (_Copy('场地与搭建', 'Venue and build'), 0.82, '48.0'),
  (_Copy('设备租赁', 'Equipment'), 0.58, '34.2'),
  (_Copy('宣传物料', 'Print and signage'), 0.36, '21.5'),
  (_Copy('餐饮', 'Catering'), 0.29, '17.0'),
  (_Copy('机动', 'Reserve'), 0.14, '8.3'),
];

const _risks = [
  (
    _Copy('网络中断', 'Network drops'),
    _Copy(
      '备用线路接在后台，切换需要不到一分钟。演示视频已存在本机。',
      'A backup line waits backstage and the switch takes under a minute. The demo video is saved on the machine.',
    ),
  ),
  (
    _Copy('演示机卡顿', 'Demo machine stalls'),
    _Copy(
      '第二台演示机开着同一个文件，换屏只需要按一个键。',
      'A second machine has the same file open, and swapping screens takes one key.',
    ),
  ),
  (
    _Copy('话筒没声音', 'A microphone goes quiet'),
    _Copy(
      '每支话筒都有备用电池，调音台旁留一支备用话筒。',
      'Every microphone has spare batteries, and one more waits at the mixing desk.',
    ),
  ),
];

const _checks = [
  (_Copy('场地钥匙交接', 'Venue keys handed over'), true),
  (_Copy('LED 屏测试画面', 'LED screen test picture'), true),
  (_Copy('演示文件备份两份', 'Demo files backed up twice'), true),
  (_Copy('话筒与电池', 'Microphones and batteries'), true),
  (_Copy('签到名单打印', 'Guest list printed'), false),
  (_Copy('体验区设备充电', 'Hands-on devices charged'), false),
  (_Copy('现场指引牌', 'Directional signs'), false),
];

const _contacts = [
  (_Copy('林悦', 'Mia Chen'), _Copy('活动负责人', 'Event lead'), 'mia@example.com'),
  (_Copy('周远', 'Leo Zhou'), _Copy('演示负责人', 'Demo lead'), 'leo@example.com'),
];
const _footer = _Copy('内部资料，请勿外传', 'Internal use only');

/// The sections that have a number and a title.
const _sections = _contents;

const _steps = [
  (
    _Copy('打开品牌页面', 'Open the brand page'),
    _Copy('在主屏幕上全屏显示，确认字幕位置。', 'Show it full screen on the main display and check the captions.'),
  ),
  (
    _Copy('连接前台电脑', 'Connect to the front desk computer'),
    _Copy(
      '从手机上连接，让观众看到远程画面。',
      'Connect from the phone so that the audience sees the remote picture.',
    ),
  ),
  (
    _Copy('滚动长文档', 'Scroll a long document'),
    _Copy('用手机上的滚动条翻到预算那一页。', 'Use the bar on the phone to reach the budget page.'),
  ),
  (
    _Copy('切换到设计稿', 'Switch to the design file'),
    _Copy('放大细节，指出版式里的改动。', 'Zoom in and point at what changed in the layout.'),
  ),
  (
    _Copy('发送一个文件', 'Send a file'),
    _Copy('把海报终稿传到手机上。', 'Send the final poster to the phone.'),
  ),
  (
    _Copy('回到首页', 'Return to the home page'),
    _Copy('断开连接，结束演示。', 'Disconnect and close the demonstration.'),
  ),
];

/// The page: drawn once as a picture, in page coordinates, and shown through
/// the window of the browser at any scroll position.
class RemotePage {
  RemotePage({required this.chinese, required this.fontFamily}) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    height = _paint(canvas);
    picture = recorder.endRecording();
  }

  final bool chinese;
  final String fontFamily;
  late final ui.Picture picture;

  /// The height of the whole page, in remote pixels.
  late final double height;

  /// How far the page can be scrolled.
  double get maxScroll => height - kPageViewport.height;

  String _t(_Copy c) => chinese ? c.zh : c.en;

  TextStyle _style(
    double size,
    Color color, {
    FontWeight weight = FontWeight.w400,
    double height = 1.6,
  }) => TextStyle(
    fontFamily: fontFamily,
    fontSize: size,
    color: color,
    fontWeight: weight,
    height: height,
    letterSpacing: chinese ? 0.6 : 0,
  );

  /// Paints [text] with its top left at [at] and returns its height.
  double _text(
    Canvas canvas,
    String text,
    Offset at,
    TextStyle style, {
    double width = _columnWidth,
    TextAlign align = TextAlign.left,
    int? maxLines,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textAlign: align,
      maxLines: maxLines,
      ellipsis: maxLines == null ? null : '...',
    )..layout(maxWidth: width);
    painter.paint(canvas, at);
    final h = painter.height;
    painter.dispose();
    return h;
  }

  double _paint(Canvas canvas) {
    canvas.drawRect(const Rect.fromLTWH(0, 0, 1920, 20000), Paint()..color = Colors.white);
    var y = _hero(canvas);

    y += 72;
    y = _contentsCard(canvas, y);

    y += 96;
    y = _heading(canvas, y, 0);
    for (final p in _overview) {
      y += _text(canvas, _t(p), Offset(_columnLeft, y), _style(32, _ink, height: 1.75)) + 26;
    }

    y += 70;
    y = _heading(canvas, y, 1);
    y = _scheduleTable(canvas, y);

    y += 96;
    y = _heading(canvas, y, 2);
    y = _stepList(canvas, y);

    y += 96;
    y = _heading(canvas, y, 3);
    for (final (name, how) in _risks) {
      y = _risk(canvas, y, _t(name), _t(how));
      y += 26;
    }

    y += 110;
    y = _heading(canvas, y, 4);
    for (final p in _venue) {
      y += _text(canvas, _t(p), Offset(_columnLeft, y), _style(32, _ink, height: 1.75)) + 26;
    }
    y += 16;
    y = _places3(canvas, y);

    y += 110;
    y = _heading(canvas, y, 5);
    y = _budgetChart(canvas, y);

    y += 110;
    y = _heading(canvas, y, 6);
    for (final (label, done) in _checks) {
      y = _check(canvas, y, _t(label), done);
    }

    y += 100;
    y = _heading(canvas, y, 7);
    y = _contactCards(canvas, y);

    y += 120;
    canvas.drawRect(Rect.fromLTWH(0, y, 1920, 1), Paint()..color = _line);
    y += 40;
    y += _text(
      canvas,
      _t(_footer),
      Offset(0, y),
      _style(26, _muted),
      width: 1920,
      align: TextAlign.center,
    );
    return y + 140;
  }

  double _hero(Canvas canvas) {
    const h = 430.0;
    const rect = Rect.fromLTWH(0, 0, 1920, h);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [Color(0xFF1F8FA6), Color(0xFF3F6BF5), Color(0xFF7C5CE6)],
          const [0, 0.55, 1],
        ),
    );
    canvas
      ..drawCircle(
        const Offset(1580, 80),
        260,
        Paint()
          ..color = const Color(0x24FFFFFF)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 60),
      )
      ..drawCircle(
        const Offset(300, 420),
        200,
        Paint()
          ..color = const Color(0x3035E8C4)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 60),
      );
    _text(
      canvas,
      _t(_title),
      const Offset(_columnLeft, 130),
      _style(104, Colors.white, weight: FontWeight.w800, height: 1.2),
    );
    _text(canvas, _t(_meta), const Offset(_columnLeft, 290), _style(30, const Color(0xE6FFFFFF)));
    return h;
  }

  double _contentsCard(Canvas canvas, double top) {
    const rows = 4;
    final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(_columnLeft, top, _columnWidth, 128.0 + rows * 62),
      const Radius.circular(24),
    );
    canvas
      ..drawRRect(card, Paint()..color = _tint)
      ..drawRRect(
        card,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0xFFD5E0FF),
      );
    _text(
      canvas,
      chinese ? '目录' : 'Contents',
      Offset(_columnLeft + 48, top + 34),
      _style(30, _accent, weight: FontWeight.w700),
    );
    for (var i = 0; i < _contents.length; i++) {
      final column = i < rows ? 0 : 1;
      final row = i < rows ? i : i - rows;
      final x = _columnLeft + 48 + column * 560;
      final yy = top + 108 + row * 62;
      _text(
        canvas,
        '${i + 1}',
        Offset(x, yy),
        _style(30, _accent, weight: FontWeight.w700),
        width: 50,
      );
      _text(canvas, _t(_contents[i]), Offset(x + 56, yy), _style(30, _ink), width: 480);
    }
    return card.bottom;
  }

  double _stepList(Canvas canvas, double top) {
    var y = top;
    for (var i = 0; i < _steps.length; i++) {
      final (name, how) = _steps[i];
      canvas
        ..drawCircle(Offset(_columnLeft + 36, y + 44), 34, Paint()..color = _tint)
        ..drawCircle(
          Offset(_columnLeft + 36, y + 44),
          34,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = const Color(0xFFD5E0FF),
        );
      _text(
        canvas,
        '${i + 1}',
        Offset(_columnLeft, y + 22),
        _style(34, _accent, weight: FontWeight.w700, height: 1.3),
        width: 72,
        align: TextAlign.center,
      );
      _text(
        canvas,
        _t(name),
        Offset(_columnLeft + 100, y + 4),
        _style(34, _ink, weight: FontWeight.w700, height: 1.35),
        width: _columnWidth - 100,
      );
      _text(
        canvas,
        _t(how),
        Offset(_columnLeft + 100, y + 52),
        _style(28, _muted, height: 1.5),
        width: _columnWidth - 100,
      );
      if (i < _steps.length - 1) {
        canvas.drawRect(
          Rect.fromLTWH(_columnLeft + 36 - 1, y + 82, 2, 54),
          Paint()..color = const Color(0xFFD5E0FF),
        );
      }
      y += 140;
    }
    return y;
  }

  double _heading(Canvas canvas, double top, int index) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(_columnLeft - 40, top + 6, 8, 62),
        const Radius.circular(4),
      ),
      Paint()..color = _accent,
    );
    final h = _text(
      canvas,
      '${index + 1}   ${_t(_sections[index])}',
      Offset(_columnLeft, top),
      _style(56, _ink, weight: FontWeight.w700, height: 1.3),
    );
    return top + h + 34;
  }

  double _scheduleTable(Canvas canvas, double top) {
    const rowH = 84.0;
    const cols = [0.0, 190.0, 800.0];
    final head = RRect.fromRectAndCorners(
      Rect.fromLTWH(_columnLeft, top, _columnWidth, rowH - 10),
      topLeft: const Radius.circular(16),
      topRight: const Radius.circular(16),
    );
    canvas.drawRRect(head, Paint()..color = const Color(0xFFF1F4F9));
    for (var c = 0; c < 3; c++) {
      _text(
        canvas,
        _t(_scheduleHead[c]),
        Offset(_columnLeft + 32 + cols[c], top + 16),
        _style(26, _muted, weight: FontWeight.w600),
        width: 360,
      );
    }
    var y = top + rowH - 10;
    for (var i = 0; i < _schedule.length; i++) {
      final (time, segment, owner) = _schedule[i];
      if (i.isOdd) {
        canvas.drawRect(
          Rect.fromLTWH(_columnLeft, y, _columnWidth, rowH),
          Paint()..color = const Color(0xFFF8FAFD),
        );
      }
      canvas.drawRect(
        Rect.fromLTWH(_columnLeft, y + rowH - 1, _columnWidth, 1),
        Paint()..color = _line,
      );
      _text(
        canvas,
        time,
        Offset(_columnLeft + 32, y + 20),
        _style(32, _accent, weight: FontWeight.w700),
        width: 150,
      );
      _text(
        canvas,
        _t(segment),
        Offset(_columnLeft + 32 + cols[1], y + 20),
        _style(32, _ink),
        width: 560,
      );
      final chip = RRect.fromRectAndRadius(
        Rect.fromLTWH(_columnLeft + 32 + cols[2] - 4, y + 16, 210, 52),
        const Radius.circular(26),
      );
      canvas.drawRRect(
        chip,
        Paint()..color = i.isEven ? const Color(0xFFE5F7F2) : const Color(0xFFEDE8FD),
      );
      _text(
        canvas,
        _t(owner),
        Offset(_columnLeft + 32 + cols[2] - 4, y + 20),
        _style(28, _ink, weight: FontWeight.w600, height: 1.35),
        width: 210,
        align: TextAlign.center,
      );
      y += rowH;
    }
    return y;
  }

  double _places3(Canvas canvas, double top) {
    const gap = 36.0;
    const w = (_columnWidth - 2 * gap) / 3;
    const h = 300.0;
    const palettes = [
      [Color(0xFF3F6BF5), Color(0xFF7C5CE6)],
      [Color(0xFF1F8FA6), Color(0xFF35C9A8)],
      [Color(0xFFF59E5B), Color(0xFFE9627C)],
    ];
    for (var i = 0; i < 3; i++) {
      final x = _columnLeft + i * (w + gap);
      final r = Rect.fromLTWH(x, top, w, h);
      final shape = RRect.fromRectAndRadius(r, const Radius.circular(22));
      canvas
        ..save()
        ..clipRRect(shape)
        ..drawRect(
          r,
          Paint()..shader = ui.Gradient.linear(r.topLeft, r.bottomRight, palettes[i]),
        )
        ..drawCircle(
          r.center + const Offset(80, -50),
          120,
          Paint()..color = const Color(0x22FFFFFF),
        )
        ..drawCircle(
          r.center + const Offset(-110, 80),
          90,
          Paint()..color = const Color(0x1AFFFFFF),
        )
        ..restore();
      _text(
        canvas,
        _t(_places[i]),
        Offset(x + 28, top + h - 70),
        _style(32, Colors.white, weight: FontWeight.w700, height: 1.3),
        width: w - 56,
      );
    }
    return top + h;
  }

  double _budgetChart(Canvas canvas, double top) {
    final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(_columnLeft, top, _columnWidth, 100.0 + _budget.length * 86),
      const Radius.circular(24),
    );
    canvas
      ..drawRRect(card, Paint()..color = const Color(0xFFF8FAFD))
      ..drawRRect(
        card,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = _line,
      );
    _text(
      canvas,
      _t(_budgetTitle),
      Offset(_columnLeft + 48, top + 30),
      _style(30, _muted, weight: FontWeight.w600),
    );
    var y = top + 100;
    const colors = [
      Color(0xFF3F6BF5),
      Color(0xFF1F8FA6),
      Color(0xFF7C5CE6),
      Color(0xFFF59E5B),
      Color(0xFF98A2B3),
    ];
    for (var i = 0; i < _budget.length; i++) {
      final (name, share, amount) = _budget[i];
      _text(canvas, _t(name), Offset(_columnLeft + 48, y + 8), _style(28, _ink), width: 300);
      const trackLeft = _columnLeft + 360;
      const trackW = 560.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(trackLeft, y + 14, trackW, 28),
          const Radius.circular(14),
        ),
        Paint()..color = const Color(0xFFE9EEF6),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(trackLeft, y + 14, trackW * share, 28),
          const Radius.circular(14),
        ),
        Paint()..color = colors[i],
      );
      _text(
        canvas,
        chinese ? '$amount 万' : '\$$amount k',
        Offset(trackLeft + trackW + 36, y + 8),
        _style(28, _ink, weight: FontWeight.w600),
        width: 200,
      );
      y += 86;
    }
    return card.bottom;
  }

  double _risk(Canvas canvas, double top, String name, String how) {
    final body = TextPainter(
      text: TextSpan(text: how, style: _style(30, _ink, height: 1.65)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: _columnWidth - 190);
    final h = math.max(150.0, 64 + body.height + 20);
    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(_columnLeft, top, _columnWidth, h),
      const Radius.circular(22),
    );
    canvas
      ..drawRRect(box, Paint()..color = const Color(0xFFFFF6E8))
      ..drawRRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0xFFF8D9A8),
      )
      ..drawCircle(
        Offset(_columnLeft + 64, top + 62),
        28,
        Paint()..color = const Color(0xFFF59E5B),
      );
    _text(
      canvas,
      '!',
      Offset(_columnLeft + 40, top + 36),
      _style(40, Colors.white, weight: FontWeight.w800, height: 1.25),
      width: 48,
      align: TextAlign.center,
    );
    _text(
      canvas,
      name,
      Offset(_columnLeft + 130, top + 22),
      _style(32, _ink, weight: FontWeight.w700, height: 1.3),
    );
    body.paint(canvas, Offset(_columnLeft + 130, top + 70));
    body.dispose();
    return top + h;
  }

  double _check(Canvas canvas, double top, String label, bool done) {
    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(_columnLeft, top + 8, 44, 44),
      const Radius.circular(12),
    );
    if (done) {
      canvas.drawRRect(box, Paint()..color = _accent);
      final tick = Path()
        ..moveTo(_columnLeft + 11, top + 31)
        ..lineTo(_columnLeft + 20, top + 41)
        ..lineTo(_columnLeft + 34, top + 21);
      canvas.drawPath(
        tick,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.white,
      );
    } else {
      canvas.drawRRect(
        box.deflate(1.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = const Color(0xFFB8C2D3),
      );
    }
    _text(
      canvas,
      label,
      Offset(_columnLeft + 78, top + 2),
      _style(32, done ? _muted : _ink, height: 1.5),
    );
    return top + 74;
  }

  double _contactCards(Canvas canvas, double top) {
    const gap = 36.0;
    const w = (_columnWidth - gap) / 2;
    for (var i = 0; i < _contacts.length; i++) {
      final (name, role, mail) = _contacts[i];
      final x = _columnLeft + i * (w + gap);
      final card = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, top, w, 190),
        const Radius.circular(22),
      );
      canvas
        ..drawRRect(card, Paint()..color = const Color(0xFFF8FAFD))
        ..drawRRect(
          card,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = _line,
        )
        ..drawCircle(
          Offset(x + 90, top + 95),
          46,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(x + 44, top + 49),
              Offset(x + 136, top + 141),
              i == 0
                  ? const [Color(0xFF3F6BF5), Color(0xFF7C5CE6)]
                  : const [Color(0xFF1F8FA6), Color(0xFF35C9A8)],
            ),
        );
      final initial = _t(name).characters.first;
      _text(
        canvas,
        initial,
        Offset(x + 44, top + 62),
        _style(46, Colors.white, weight: FontWeight.w700, height: 1.3),
        width: 92,
        align: TextAlign.center,
      );
      _text(
        canvas,
        _t(name),
        Offset(x + 170, top + 32),
        _style(34, _ink, weight: FontWeight.w700, height: 1.35),
        width: w - 190,
      );
      _text(canvas, _t(role), Offset(x + 170, top + 82), _style(26, _muted), width: w - 190);
      _text(canvas, mail, Offset(x + 170, top + 124), _style(26, _accent), width: w - 190);
    }
    return top + 190;
  }

  /// One picture of the display with the page [scroll] pixels from the top, as
  /// bitmaps of [scale] pixels per remote pixel.
  ui.Image render(double scroll, {int scale = 2}) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(scale.toDouble());
    // The desktop behind the window shows only in the corners.
    canvas.drawRect(Offset.zero & kScrollDisplay, Paint()..color = const Color(0xFFDCE3F0));

    // The page.
    canvas
      ..save()
      ..clipRect(const Rect.fromLTWH(0, _chrome, 1920, 1080 - _chrome - _taskbarHeight))
      ..translate(0, _chrome - scroll)
      ..drawPicture(picture)
      ..restore();
    _scrollbar(canvas, scroll);
    _browser(canvas);
    _taskbar(canvas);

    final dpr = scale;
    final done = recorder.endRecording();
    final image = done.toImageSync(
      (kScrollDisplay.width * dpr).round(),
      (kScrollDisplay.height * dpr).round(),
    );
    done.dispose();
    return image;
  }

  void _scrollbar(Canvas canvas, double scroll) {
    final track = kPageViewport.height;
    final thumb = math.max(80.0, track * track / height);
    final top = _chrome + (scroll / maxScroll) * (track - thumb - 16) + 8;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(1900, top, 10, thumb), const Radius.circular(5)),
      Paint()..color = const Color(0x99667085),
    );
  }

  void _browser(Canvas canvas) {
    // The strip of tabs.
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1920, _tabsHeight),
      Paint()..color = const Color(0xFFDEE4EF),
    );
    final tab = RRect.fromRectAndCorners(
      const Rect.fromLTWH(14, 8, 440, _tabsHeight - 8),
      topLeft: const Radius.circular(14),
      topRight: const Radius.circular(14),
    );
    canvas.drawRRect(tab, Paint()..color = const Color(0xFFF7F9FC));
    canvas.drawCircle(const Offset(42, 29), 9, Paint()..color = _accent);
    _text(
      canvas,
      _t(_tab),
      const Offset(66, 9),
      _style(22, _ink, height: 1.4),
      width: 340,
      maxLines: 1,
    );
    _glyphX(canvas, const Offset(424, 29), 7, _muted);
    // Window buttons.
    _glyphMinus(canvas, const Offset(1740, 23), 10, _ink);
    canvas.drawRect(
      Rect.fromCenter(center: const Offset(1812, 23), width: 18, height: 18),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = _ink,
    );
    _glyphX(canvas, const Offset(1884, 23), 10, _ink);

    // The tool bar with the address.
    canvas.drawRect(
      const Rect.fromLTWH(0, _tabsHeight, 1920, _toolsHeight),
      Paint()..color = const Color(0xFFF7F9FC),
    );
    canvas.drawRect(const Rect.fromLTWH(0, _chrome - 1, 1920, 1), Paint()..color = _line);
    final field = RRect.fromRectAndRadius(
      const Rect.fromLTWH(210, _tabsHeight + 9, 1300, 40),
      const Radius.circular(20),
    );
    canvas.drawRRect(field, Paint()..color = const Color(0xFFE9EEF6));
    _text(
      canvas,
      _address,
      const Offset(252, _tabsHeight + 12),
      _style(24, _ink, height: 1.4),
      width: 1100,
    );
    canvas.drawCircle(
      const Offset(232, _tabsHeight + 29),
      7,
      Paint()..color = const Color(0xFF2FA37A),
    );
    _glyphArrow(canvas, const Offset(50, _tabsHeight + 29), left: true);
    _glyphArrow(canvas, const Offset(112, _tabsHeight + 29), left: false);
    canvas.drawArc(
      Rect.fromCenter(center: const Offset(168, _tabsHeight + 29), width: 24, height: 24),
      -1.2,
      4.6,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = _muted,
    );
  }

  void _taskbar(Canvas canvas) {
    const top = 1080 - _taskbarHeight;
    canvas.drawRect(
      const Rect.fromLTWH(0, top, 1920, _taskbarHeight),
      Paint()..color = const Color(0xFFEAEFF7),
    );
    canvas.drawRect(const Rect.fromLTWH(0, top, 1920, 1), Paint()..color = _line);
    // Start, and a few apps in the middle.
    const colors = [
      Color(0xFF3F6BF5),
      Color(0xFF1F8FA6),
      Color(0xFFF59E5B),
      Color(0xFF7C5CE6),
      Color(0xFF2FA37A),
    ];
    const startX = 960.0 - 3 * 56 + 28;
    for (var i = 0; i < 6; i++) {
      final cx = startX + i * 56;
      if (i == 0) {
        for (final (dx, dy) in const [(-8.0, -8.0), (2.0, -8.0), (-8.0, 2.0), (2.0, 2.0)]) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(cx + dx, top + 28 + dy - 6, 7, 7),
              const Radius.circular(1.5),
            ),
            Paint()..color = _accent,
          );
        }
        continue;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, top + 28), width: 28, height: 28),
          const Radius.circular(8),
        ),
        Paint()..color = colors[i - 1],
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: const Offset(startX + 56, top + _taskbarHeight - 5),
          width: 18,
          height: 4,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = _accent,
    );
    _text(
      canvas,
      '10:08',
      const Offset(1790, top + 4),
      _style(22, _ink, height: 1.2),
      width: 100,
      align: TextAlign.center,
    );
    _text(
      canvas,
      chinese ? '2026/11/24' : '11/24/2026',
      const Offset(1770, top + 28),
      _style(20, _muted, height: 1.2),
      width: 140,
      align: TextAlign.center,
    );
  }

  void _glyphArrow(Canvas canvas, Offset c, {required bool left}) {
    final m = left ? 1.0 : -1.0;
    final path = Path()
      ..moveTo(c.dx + 10 * m, c.dy)
      ..lineTo(c.dx - 10 * m, c.dy)
      ..moveTo(c.dx - 2 * m, c.dy - 8)
      ..lineTo(c.dx - 10 * m, c.dy)
      ..lineTo(c.dx - 2 * m, c.dy + 8);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = _muted,
    );
  }

  void _glyphX(Canvas canvas, Offset c, double r, Color color) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas
      ..drawLine(c + Offset(-r, -r), c + Offset(r, r), p)
      ..drawLine(c + Offset(-r, r), c + Offset(r, -r), p);
  }

  void _glyphMinus(Canvas canvas, Offset c, double r, Color color) => canvas.drawLine(
    c + Offset(-r, 0),
    c + Offset(r, 0),
    Paint()
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..color = color,
  );
}

/// A session whose picture is [page] and which scrolls it when the phone
/// sends scrolling. The other things of the mock are left as they are.
class DocumentSession extends MockRemoteSession {
  DocumentSession({
    required super.options,
    required super.sessionId,
    required super.peerId,
    required super.peerName,
    required super.viewerName,
    required super.peerPlatform,
    required this.page,
  });

  final RemotePage page;
  final _frames = StreamController<ui.Image>.broadcast();
  ui.Image? _shown;
  ui.Image? _older;
  ui.Image? _oldest;
  double _scroll = 0;
  bool _changed = true;

  /// How far the page is scrolled, in remote pixels.
  double get scroll => _scroll;

  set scroll(double value) {
    final next = value.clamp(0.0, page.maxScroll).toDouble();
    if (next == _scroll) return;
    _scroll = next;
    _changed = true;
  }

  @override
  Stream<ui.Image>? get frames => _frames.stream;

  @override
  ui.Image? get latestFrame => _shown ??= page.render(_scroll);

  @override
  void sendScroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) {
    super.sendScroll(dx, dy, phase: phase, momentum: momentum);
    scroll = _scroll + dy;
  }

  /// Draws the page again if it was scrolled since the last picture.
  void refresh() {
    if (!_changed) return;
    _changed = false;
    final image = page.render(_scroll);
    // An image is let go only after two newer ones were shown.
    _oldest?.dispose();
    _oldest = _older;
    _older = _shown;
    _shown = image;
    _frames.add(image);
  }

  void releaseImages() {
    for (final image in [_shown, _older, _oldest]) {
      image?.dispose();
    }
    _shown = _older = _oldest = null;
    unawaited(_frames.close());
  }
}
