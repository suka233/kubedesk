import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark.dart';

import 'match_split_stage.dart' show StagePalette;
import 'recorder.dart';
import 'remote_app_demo.dart' show DemoIconKind, kDemoFont, paintDemoIcon;
import 'signature_stage.dart';

// What the scenes of a window's thin bar and of the system's Remote Desktop share: a computer
// with a desktop of its own on the stage (a wallpaper and a task bar that look like no real
// system's), the lines at the bottom, which the camera leaves alone, and the way the end of a
// recording runs into its beginning.

/// The desktop of the computer on the left, and its task bar.
const kDeskSize = Size(1280, 800);
const kDeskTaskbar = 48.0;

/// How long the last picture of a recording takes to become the first.
const kLoopFade = 0.4;

/// The progress from 0 to 1 of something that began [at] and takes [seconds].
double progressOf(Duration now, Duration? at, double seconds, [Curve curve = Curves.easeInOut]) {
  if (at == null) return 0;
  final t = (now - at).inMicroseconds / (seconds * Duration.microsecondsPerSecond);
  return curve.transform(t.clamp(0.0, 1.0));
}

/// Draws [text] with its left edge (or its middle) at [at], centred vertically on it.
Size deskText(
  Canvas canvas,
  String text,
  Offset at, {
  required double size,
  required Color color,
  FontWeight weight = FontWeight.w500,
  bool center = false,
  bool right = false,
  double maxWidth = double.infinity,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: kDemoFont,
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: 1.15,
        decoration: TextDecoration.none,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  final dx = center
      ? painter.width / 2
      : right
      ? painter.width
      : 0.0;
  painter.paint(canvas, at - Offset(dx, painter.height / 2));
  final drawn = painter.size;
  painter.dispose();
  return drawn;
}

typedef _Line = ({Duration at, String text, String? note, bool strong});

/// The lines at the bottom of the picture, at one size whatever the camera does, and the first
/// picture coming back over the last ones.
class StageFront {
  StageFront(this._run, this._name);

  final MediaRecorder _run;
  final String _name;
  final _lines = <_Line>[];
  ui.Image? _first;

  /// Says [text] from now on, with [note] in small under it.
  void say(String text, {String? note, bool strong = false}) =>
      _lines.add((at: _run.elapsed, text: text, note: note, strong: strong));

  /// Reads back the first picture of the recording, once it is written.
  Future<void> keepFirst() async {
    final file = File('${Platform.environment['KD_MEDIA_DIR']}/$_name/frame-000000.png');
    _first = await _run.tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(file.readAsBytesSync());
      return (await codec.getNextFrame()).image;
    });
  }

  void dispose() => _first?.dispose();

  void paint(Canvas canvas, Size size) {
    final now = _run.elapsed;
    final at = _lines.length - 1;
    if (at >= 0) {
      final t = _lines[at].at == Duration.zero ? 1.0 : progressOf(now, _lines[at].at, 0.36);
      if (at > 0) _pill(canvas, size, _lines[at - 1], 1 - t * 2, 0);
      _pill(canvas, size, _lines[at], t * 2 - 1, 1 - t);
    }
    final left = (_run.spec.duration - now).inMicroseconds / Duration.microsecondsPerSecond;
    if (_first case final first? when left < kLoopFade) {
      canvas.drawImageRect(
        first,
        Offset.zero & Size(first.width.toDouble(), first.height.toDouble()),
        Offset.zero & size,
        Paint()..color = Color.fromRGBO(0, 0, 0, Curves.easeInOut.transform(1 - left / kLoopFade)),
      );
    }
  }

  void _pill(Canvas canvas, Size size, _Line line, double opacity, double rise) {
    if (opacity <= 0) return;
    canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, opacity.clamp(0.0, 1.0)));
    void pill(String text, double y, double fontSize, Color color, double padX, double height) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: kDemoFont,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            color: Colors.white,
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final box = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(size.width / 2, y),
          width: painter.width + padX * 2,
          height: height,
        ),
        Radius.circular(height / 2),
      );
      canvas
        ..drawRRect(
          box.shift(const Offset(0, 6)),
          Paint()
            ..color = const Color(0x40101C3C)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
        )
        ..drawRRect(box, Paint()..color = color);
      painter
        ..paint(canvas, Offset(size.width / 2 - painter.width / 2, y - painter.height / 2))
        ..dispose();
    }

    final note = line.note;
    final y = (note == null ? 642.0 : 622.0) + 8 * rise;
    if (line.strong) {
      pill(line.text, y, 30, const Color(0xF7101D45), 32, 60);
    } else {
      pill(line.text, y, 25, const Color(0xE8152449), 26, 50);
    }
    if (note != null) pill(note, y + 46, 17, const Color(0xE8425076), 16, 32);
    canvas.restore();
  }
}

/// The body of a computer around [screen], on a foot where it has one.
void paintDeskMonitor(Canvas canvas, Rect screen, StagePalette palette, {double foot = 40}) {
  final wide = screen.width;
  final centre = screen.center.dx;
  if (foot > 0) {
    final base = screen.bottom + 7 + foot;
    canvas.drawOval(
      Rect.fromCenter(center: Offset(centre, base + 5), width: wide * 0.46, height: foot * 0.26),
      Paint()
        ..color = const Color(0x40101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    final neck = wide * 0.045;
    canvas
      ..drawPath(
        Path()
          ..moveTo(centre - neck, screen.bottom + 6)
          ..lineTo(centre + neck, screen.bottom + 6)
          ..lineTo(centre + neck * 1.3, base)
          ..lineTo(centre - neck * 1.3, base)
          ..close(),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(centre - neck * 1.3, 0),
            Offset(centre + neck * 1.3, 0),
            const [Color(0xFFB9BFCC), Color(0xFFE9ECF2), Color(0xFFAEB5C3)],
            const [0, 0.5, 1],
          ),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(centre, base), width: wide * 0.24, height: 7),
          const Radius.circular(3.5),
        ),
        Paint()..color = const Color(0xFFC4CAD6),
      );
  }
  final body = RRect.fromRectAndRadius(screen.inflate(7), const Radius.circular(11));
  canvas
    ..drawRRect(
      body.shift(const Offset(0, 9)),
      Paint()
        ..color = const Color(0x55101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 17),
    )
    ..drawRRect(body, Paint()..color = palette.bezel)
    ..drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x33FFFFFF),
    );
}

/// A button of the task bar: null for the app itself, and what else is open next to it.
typedef DeskTask = ({DemoIconKind? kind, IconData? icon, Color? tint, bool focused, double appear});

/// What the screen of the computer on the left shows: the desktop at its own size, fitted into
/// [area] of the stage.
class DeskScreen extends StatelessWidget {
  const DeskScreen({
    super.key,
    required this.area,
    required this.tasks,
    required this.clock,
    required this.date,
    required this.children,
  });

  final Rect area;
  final List<DeskTask> tasks;
  final String clock;
  final String date;

  /// The windows, back to front.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Positioned.fromRect(
    rect: area,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: FittedBox(
        fit: BoxFit.fill,
        child: SizedBox.fromSize(
          size: kDeskSize,
          child: Stack(
            children: [
              const Positioned.fill(
                child: RepaintBoundary(child: CustomPaint(painter: _WallpaperPainter())),
              ),
              ...children,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: kDeskTaskbar,
                child: _Taskbar(tasks: tasks, clock: clock, date: date),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A window on that desktop: a shadow and round corners about [child].
class DeskWindow extends StatelessWidget {
  const DeskWindow({
    super.key,
    required this.rect,
    required this.child,
    this.radius = 8,
    this.appear = 1,
  });

  final Rect rect;
  final double radius;

  /// How far the window has come up: 0 to 1.
  final double appear;
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned.fromRect(
    rect: rect,
    child: IgnorePointer(
      ignoring: appear < 0.5,
      child: Opacity(
        opacity: appear.clamp(0.0, 1.0),
        child: Transform.scale(
          scale: 0.92 + 0.08 * appear,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              boxShadow: const [
                BoxShadow(color: Color(0x73101C3C), blurRadius: 44, offset: Offset(0, 18)),
                BoxShadow(color: Color(0x40101C3C), blurRadius: 5),
              ],
            ),
            child: ClipRRect(borderRadius: BorderRadius.circular(radius), child: child),
          ),
        ),
      ),
    ),
  );
}

class _Taskbar extends StatelessWidget {
  const _Taskbar({required this.tasks, required this.clock, required this.date});

  final List<DeskTask> tasks;
  final String clock;
  final String date;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _TrayPainter(clock, date),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(width: 54, child: CustomPaint(painter: _OrbPainter())),
        for (final task in tasks)
          SizedBox(
            width: 54 * task.appear,
            child: Opacity(
              opacity: task.appear,
              child: OverflowBox(maxWidth: 54, child: _button(task)),
            ),
          ),
      ],
    ),
  );

  Widget _button(DeskTask task) => Stack(
    alignment: Alignment.center,
    children: [
      if (task.focused)
        Container(
          width: 44,
          height: 40,
          decoration: BoxDecoration(
            color: const Color(0x2EFFFFFF),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      Positioned(
        top: 8,
        child: switch (task) {
          (icon: final icon?, kind: _, tint: final tint, focused: _, appear: _) => Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(7)),
            child: Icon(icon, size: 18, color: Colors.white),
          ),
          (icon: _, kind: final kind?, tint: _, focused: _, appear: _) => SizedBox.square(
            dimension: 28,
            child: CustomPaint(painter: DemoIconPainter(kind)),
          ),
          _ => const BrandMark(size: 28),
        },
      ),
      Positioned(
        bottom: 4,
        child: Container(
          width: task.focused ? 18 : 7,
          height: 3,
          decoration: BoxDecoration(
            color: task.focused ? const Color(0xFF8FA0FF) : const Color(0x99FFFFFF),
            borderRadius: BorderRadius.circular(1.5),
          ),
        ),
      ),
    ],
  );
}

class DemoIconPainter extends CustomPainter {
  const DemoIconPainter(this.kind);

  final DemoIconKind kind;

  @override
  void paint(Canvas canvas, Size size) => paintDemoIcon(canvas, Offset.zero & size, kind);

  @override
  bool shouldRepaint(DemoIconPainter old) => old.kind != kind;
}

/// The start button.
class _OrbPainter extends CustomPainter {
  const _OrbPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final orb = size.center(Offset.zero);
    canvas
      ..drawCircle(
        orb,
        13,
        Paint()
          ..shader = ui.Gradient.linear(orb.translate(-13, -13), orb.translate(13, 13), const [
            Color(0xFF5BE3C8),
            Color(0xFF7C8CFF),
          ]),
      )
      ..drawCircle(orb, 5, Paint()..color = const Color(0xCCFFFFFF));
  }

  @override
  bool shouldRepaint(_OrbPainter old) => false;
}

/// The task bar itself and what is at its end: the connection, the sound, the clock.
class _TrayPainter extends CustomPainter {
  const _TrayPainter(this.clock, this.date);

  final String clock;
  final String date;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = const Color(0xE6101A2E))
      ..drawRect(Rect.fromLTWH(0, 0, size.width, 1.2), Paint()..color = const Color(0x2AFFFFFF));
    final y = size.height / 2;
    const white = Color(0xCCFFFFFF);
    final glyph = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..color = white;
    final wifi = Offset(size.width - 168, y + 5);
    for (var i = 1; i <= 3; i++) {
      canvas.drawArc(Rect.fromCircle(center: wifi, radius: i * 4.4), -2.3, 1.46, false, glyph);
    }
    canvas
      ..drawCircle(wifi, 1.6, Paint()..color = white)
      ..drawPath(
        Path()
          ..moveTo(size.width - 134, y - 3)
          ..lineTo(size.width - 129, y - 3)
          ..lineTo(size.width - 123, y - 8)
          ..lineTo(size.width - 123, y + 8)
          ..lineTo(size.width - 129, y + 3)
          ..lineTo(size.width - 134, y + 3)
          ..close(),
        Paint()..color = white,
      );
    const ink = Color(0xE6FFFFFF);
    deskText(canvas, clock, Offset(size.width - 20, y - 8), size: 14, color: ink, right: true);
    deskText(canvas, date, Offset(size.width - 20, y + 9), size: 12, color: ink, right: true);
  }

  @override
  bool shouldRepaint(_TrayPainter old) => old.clock != clock || old.date != date;
}

/// Deep blue water with a few soft lights. It is nobody's picture.
class _WallpaperPainter extends CustomPainter {
  const _WallpaperPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [Color(0xFF15305A), Color(0xFF235F98), Color(0xFF2F93A6)],
          const [0, 0.55, 1],
        ),
    );
    void light(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(size.width * x, size.height * y),
      size.height * r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * r * 0.5),
    );
    light(0.08, 0.1, 0.46, const Color(0x6648BFF4));
    light(0.8, 0.02, 0.36, const Color(0x558E7BFF));
    light(0.94, 0.92, 0.5, const Color(0x6635E8C4));
    for (var i = 0; i < 5; i++) {
      final y = size.height * (0.56 + i * 0.1);
      final path = Path()..moveTo(0, y);
      for (var x = 0.0; x <= size.width; x += 20) {
        path.lineTo(x, y + math.sin(x / 145 + i) * 10);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Color.fromARGB(17 + i * 3, 255, 255, 255),
      );
    }
  }

  @override
  bool shouldRepaint(_WallpaperPainter old) => false;
}

/// Where a rectangle of the desktop is on the stage, with its screen at [area].
Rect deskRect(Rect area, Rect desktop) {
  final scale = area.width / kDeskSize.width;
  return Rect.fromLTWH(
    area.left + desktop.left * scale,
    area.top + desktop.top * scale,
    desktop.width * scale,
    desktop.height * scale,
  );
}

/// A place on a button where the pointer leaves its words free.
Offset beside(Rect button) => Offset(
  button.right - button.width * 0.12,
  button.bottom - button.height * 0.2,
);

/// The recording of a scene that is as long as [seconds].
MediaSpec deskSpec(double seconds, double poster, {int fps = 30}) => MediaSpec(
  size: kStageSize,
  pixelRatio: kStageRatio,
  fps: fps,
  duration: Duration(milliseconds: (seconds * 1000).round()),
  posterAt: Duration(milliseconds: (poster * 1000).round()),
  fixedPointerSize: true,
);
