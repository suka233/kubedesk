import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import 'signature_stage.dart';

// The split stage of the window matching scene: the controller's window on the
// left, the screens of the controlled Mac on the right, both drawn at one scale
// (a pixel of either screen is [kSplitScale] stage pixels), so that equal sizes
// look equal.

/// Stage pixels per logical pixel of the app inside the window on the left.
const kShellScale = 0.4;

/// Stage pixels per physical pixel of either screen. The window is drawn with
/// the stage's pixel ratio, so a logical pixel of the app is 10/7 physical
/// pixels.
const kSplitScale = kShellScale / kStageRatio;

/// Height of the tab strip above the picture area, in logical pixels of the app.
const kTabStripHeight = 40.0;

/// Top left of the window (its tab strip) and of the screens on the right.
const kWindowOrigin = Offset(50, 136);
const kHostOrigin = Offset(600, 152);

/// The largest picture area the stage has room for, in physical pixels.
const kStageArea = Size(1680, 1400);

/// Top left of the picture area of the window, on the stage.
Offset get kAreaOrigin => kWindowOrigin + const Offset(0, kTabStripHeight * kShellScale);

/// The window as the stage draws it for a picture area of [area] logical pixels.
Rect windowRectFor(Size area) => Rect.fromLTWH(
  kWindowOrigin.dx,
  kWindowOrigin.dy,
  area.width * kShellScale,
  (area.height + kTabStripHeight) * kShellScale,
);

/// Words on the stage.
class SplitWords {
  const SplitWords._(
    this.windowTitle,
    this.windowRole,
    this.hostTitle,
    this.hostRole,
    this.window,
    this.screen,
    this.virtual,
    this.physical,
    this.moved,
    this.caption,
    this.follow,
    this.blackBar,
    this.sayBars,
    this.sayVirtual,
    this.sayDrag,
  );

  static const zh = SplitWords._(
    '你的窗口',
    '控制端',
    '对方的 Mac',
    '被控端',
    '窗口',
    '屏幕',
    '虚拟屏',
    '实体屏',
    '窗口已搬到虚拟屏',
    '窗口多大，远端屏幕就多大',
    '停手 0.4 秒\n后跟随',
    '黑边',
    '窗口比对方的屏幕宽，画面两侧有黑边',
    '对方的 Mac 新建了一块和窗口一样大的虚拟屏',
    '拖动窗口，对方的屏幕跟着变',
  );

  static const en = SplitWords._(
    'Your window',
    'Controller',
    'The Mac you control',
    'Host',
    'Window',
    'Screen',
    'Virtual screen',
    'Physical screen',
    'Window moved to the virtual screen',
    'The remote screen is as big as your window',
    'after 0.4 s\nit follows',
    'Black bar',
    'The window is wider than the screen, so the picture has black bars',
    'The Mac adds a virtual screen as big as your window',
    'Drag the window and the remote screen follows',
  );

  final String windowTitle;
  final String windowRole;
  final String hostTitle;
  final String hostRole;
  final String window;
  final String screen;
  final String virtual;
  final String physical;
  final String moved;
  final String caption;

  /// Under the link while the screen waits for the window to rest.
  final String follow;
  final String blackBar;

  /// What the line at the bottom says before the closing line, in turn.
  final String sayBars;
  final String sayVirtual;
  final String sayDrag;
}

/// A value that settles on its target with a little overshoot.
class _Spring {
  _Spring(this.value) : target = value;

  double value;
  double target;
  double _velocity = 0;

  void step(double seconds, {double omega = 13, double zeta = 0.62}) {
    const slice = 1 / 240;
    var left = seconds;
    while (left > 0) {
      final dt = math.min(slice, left);
      final accel = -omega * omega * (value - target) - 2 * zeta * omega * _velocity;
      _velocity += accel * dt;
      value += _velocity * dt;
      left -= dt;
    }
  }

  void jump(double to) {
    value = target = to;
    _velocity = 0;
  }
}

/// What the stage shows of the controlled Mac and of the sizes, brought up to
/// date once per frame from the session itself: the picture of the screen it
/// shows, the size of the screen that matches the window, and the window.
class SplitStageModel extends ChangeNotifier {
  SplitStageModel({
    required this.area,
    required this.screen,
    this.pixelRatio = kStageRatio,
  }) {
    final size = matchWindowSizeFor(
      MatchArea(size: area.value, pixelRatio: pixelRatio, screen: screen),
      MatchHiDpi.auto,
    );
    _window = Size(size!.width.toDouble(), size.height.toDouble());
  }

  /// The session with the controlled Mac, once it is open.
  MockRemoteSession? session;

  /// The picture area of the window, in logical pixels of the app.
  final ValueListenable<Size> area;

  /// The resolution of the screen the window is on, which limits the match.
  final Size screen;
  final double pixelRatio;

  /// The size the other computer is asked for now, in physical pixels.
  Size get window => _window;
  late Size _window;

  /// The physical screen the tab showed before the match, in its pixels.
  Size physical = Size.zero;

  /// The picture of that screen, as it was when the match began.
  ui.Image? physicalImage;

  /// The picture of the screen that matches the window, or null while there is
  /// none. Owned by the session: it is only good for the frame it was read in.
  ui.Image? hostImage;

  /// The size of the screen that matches the window as the other computer
  /// made it, or null while there is none.
  Size? matched;

  /// The size the screen is drawn at, which settles on [matched].
  Size get drawn => Size(_width.value, _height.value);
  final _width = _Spring(0);
  final _height = _Spring(0);
  final _appear = _Spring(0);

  /// When the screen of the match came up.
  Duration? matchedAt;

  /// When the window last changed its size.
  Duration _changedAt = const Duration(days: -1);
  Duration _now = Duration.zero;
  Duration get now => _now;
  Duration _last = Duration.zero;

  /// The lines at the bottom of the stage, each from the time it was said.
  final lines = <({Duration at, String text, bool strong})>[];

  /// Puts a new line at the bottom from now on.
  void say(String text, {bool strong = false}) => lines.add((at: _now, text: text, strong: strong));

  /// The window and the screen have the same size.
  bool get inSync => matched != null && matched == _window;

  /// The window is being resized right now.
  bool get dragging => (_now - _changedAt) < const Duration(milliseconds: 100);

  /// How far the pause after the last change of the window is: the screen is
  /// asked for its new size once it is over.
  double get pause {
    if (matched == null || inSync || dragging) return 0;
    return ((_now - _changedAt).inMicroseconds / kMatchWindowDebounce.inMicroseconds).clamp(
      0.0,
      1.0,
    );
  }

  /// 0 before the screen of the match comes, 1 once it is up.
  double get appear => _appear.value;

  /// How far the physical screen has stepped back to make room: 0 to 1.
  double get stepBack {
    final at = matchedAt;
    if (at == null) return 0;
    final t = ((_now - at).inMicroseconds / 600000).clamp(0.0, 1.0);
    return Curves.easeInOutCubic.transform(t);
  }

  /// 0 to 1 over the half second after the screen of the match came up.
  double get ping {
    final at = matchedAt;
    if (at == null) return 0;
    return ((_now - at).inMicroseconds / 900000).clamp(0.0, 1.0);
  }

  /// Where the screen of the match is, on the stage.
  Rect get hostRect => Rect.fromLTWH(
    kHostOrigin.dx,
    kHostOrigin.dy,
    drawn.width * kSplitScale,
    drawn.height * kSplitScale,
  );

  /// Where the physical screen is before the match.
  Rect get physicalRect => Rect.fromLTWH(
    kHostOrigin.dx,
    kHostOrigin.dy,
    physical.width * kSplitScale,
    physical.height * kSplitScale,
  );

  /// Reads the session once for the frame at [now]; call it after the session
  /// has drawn its frame.
  void tick(Duration now) {
    final dt = ((now - _last).inMicroseconds / Duration.microsecondsPerSecond).clamp(0.0, 0.1);
    _last = now;
    _now = now;

    final next = matchWindowSizeFor(
      MatchArea(size: area.value, pixelRatio: pixelRatio, screen: screen),
      MatchHiDpi.auto,
    )!;
    final size = Size(next.width.toDouble(), next.height.toDouble());
    if (size != _window) {
      _window = size;
      _changedAt = now;
    }

    final session = this.session;
    if (session == null) {
      notifyListeners();
      return;
    }
    final state = session.matchWindowState;
    final id = session.activeDisplayId;
    final frame = id == null ? null : session.latestFrameForDisplay(id);
    final display = state.display;
    if (display == null) {
      // Keep a handle of the picture: the session lets go of its own.
      physicalImage?.dispose();
      physicalImage = frame?.clone();
      final shown = session.currentDisplays.where((d) => d.id == id).firstOrNull;
      if (shown != null) physical = Size(shown.width.toDouble(), shown.height.toDouble());
      hostImage = null;
    } else {
      hostImage = frame;
      final target = Size(display.width.toDouble(), display.height.toDouble());
      if (matched == null) {
        matchedAt = now;
        _width.jump(target.width);
        _height.jump(target.height);
        _appear
          ..jump(0)
          ..target = 1;
      }
      matched = target;
      _width.target = target.width;
      _height.target = target.height;
      _width.step(dt, omega: 14, zeta: 0.66);
      _height.step(dt, omega: 14, zeta: 0.66);
      _appear.step(dt, omega: 15, zeta: 0.6);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    physicalImage?.dispose();
    super.dispose();
  }
}

/// The brand backdrop, the window of the controller on the left and the screens
/// of the controlled Mac on the right, with their sizes and what links them.
class SplitStage extends StatelessWidget {
  const SplitStage({
    super.key,
    required this.model,
    required this.windowKey,
    required this.shell,
    required this.words,
  });

  final SplitStageModel model;
  final GlobalKey windowKey;

  /// The application, which fills the window.
  final Widget shell;
  final SplitWords words;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final palette = StagePalette(dark);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          const StageBackdrop(),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _HostPainter(model, palette, words)),
            ),
          ),
          StageHeading(
            origin: kWindowOrigin,
            title: words.windowTitle,
            role: words.windowRole,
            palette: palette,
          ),
          StageHeading(
            origin: kHostOrigin,
            title: words.hostTitle,
            role: words.hostRole,
            palette: palette,
          ),
          ValueListenableBuilder<Size>(
            valueListenable: model.area,
            builder: (context, area, _) {
              final rect = windowRectFor(area);
              return Positioned.fromRect(
                rect: rect,
                child: DecoratedBox(
                  key: windowKey,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: stageShadows(dark: dark),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: FittedBox(
                      alignment: Alignment.topLeft,
                      child: _ShellBox(
                        size: Size(area.width, area.height + kTabStripHeight),
                        child: shell,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          ListenableBuilder(
            listenable: model,
            builder: (context, _) => _Labels(model: model, words: words, palette: palette),
          ),
        ],
      ),
    );
  }
}

/// The application at its own size, with menus and tooltips opening inside it
/// (so that they are scaled with the window and kept in it).
class _ShellBox extends StatefulWidget {
  const _ShellBox({required this.size, required this.child});

  final Size size;
  final Widget child;

  @override
  State<_ShellBox> createState() => _ShellBoxState();
}

class _ShellBoxState extends State<_ShellBox> {
  late final OverlayEntry _entry = OverlayEntry(builder: (_) => widget.child);

  @override
  void dispose() {
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
    size: widget.size,
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(size: widget.size),
      child: Overlay(initialEntries: [_entry]),
    ),
  );
}

class StagePalette {
  StagePalette(this.dark)
    : ink = dark ? const Color(0xFFEEF3FF) : const Color(0xFF12214A),
      inkSoft = dark ? const Color(0xB3EEF3FF) : const Color(0xB312214A),
      chip = dark ? const Color(0x38FFFFFF) : const Color(0xE6FFFFFF),
      chipEdge = dark ? const Color(0x2EFFFFFF) : const Color(0x99FFFFFF),
      pill = dark ? const Color(0x33FFFFFF) : const Color(0x6612214A),
      amber = const Color(0xFFE59500),
      amberInk = dark ? const Color(0xFFFFC85A) : const Color(0xFF8A5200),
      green = const Color(0xFF18A874),
      greenInk = dark ? const Color(0xFF6FE3B8) : const Color(0xFF0B6B4A),
      accent = dark ? const Color(0xFF8E9CFF) : const Color(0xFF3B4FE0),
      bezel = const Color(0xFF12151B);

  final bool dark;
  final Color ink;
  final Color inkSoft;
  final Color chip;
  final Color chipEdge;
  final Color pill;
  final Color amber;
  final Color amberInk;
  final Color green;
  final Color greenInk;
  final Color accent;
  final Color bezel;
}

TextStyle stageText(
  BuildContext context,
  double size,
  Color color, {
  FontWeight weight = FontWeight.w500,
}) => Theme.of(context).textTheme.bodyMedium!.copyWith(
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: 1.2,
  decoration: TextDecoration.none,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// A title above one side, with the role of that side beside it.
class StageHeading extends StatelessWidget {
  const StageHeading({
    super.key,
    required this.origin,
    required this.title,
    required this.role,
    required this.palette,
    this.top = 58,
  });

  final Offset origin;
  final String title;
  final String role;
  final StagePalette palette;

  /// Where the line of the heading starts, from the top of the stage.
  final double top;

  @override
  Widget build(BuildContext context) => Positioned(
    left: origin.dx,
    top: top,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          title,
          style: stageText(context, 22, palette.ink, weight: FontWeight.w700),
        ),
        const SizedBox(width: 10),
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.pill,
            borderRadius: BorderRadius.circular(99),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            child: Text(
              role,
              style: stageText(
                context,
                13,
                palette.dark ? palette.ink : Colors.white,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The sizes, what links the two sides, the word on the physical screen and the
/// closing line.
class _Labels extends StatelessWidget {
  const _Labels({
    required this.model,
    required this.words,
    required this.palette,
  });

  final SplitStageModel model;
  final SplitWords words;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) {
    final window = model.window;
    final matched = model.matched;
    final sync = model.inSync;
    final dot = sync ? palette.green : palette.amber;
    final ink = sync ? palette.greenInk : palette.amberInk;
    final hostSize = matched ?? model.physical;
    final back = model.stepBack;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: kWindowOrigin.dx,
          top: 96,
          child: _SizeChip(
            label: words.window,
            size: window,
            dot: dot,
            ink: ink,
            palette: palette,
          ),
        ),
        Positioned(
          left: kHostOrigin.dx,
          top: 96,
          child: _SizeChip(
            label: matched == null ? words.screen : words.virtual,
            size: hostSize,
            dot: dot,
            ink: ink,
            palette: palette,
          ),
        ),
        if (matched == null) ..._blackBars(context),
        if (matched != null && !sync)
          Positioned(
            left: 520,
            width: 80,
            top: kHostOrigin.dy + 126 + 24,
            child: Text(
              words.follow,
              textAlign: TextAlign.center,
              style: stageText(context, 12.5, palette.amberInk, weight: FontWeight.w600),
            ),
          ),
        Positioned(
          left: 560 - 22,
          top: kHostOrigin.dy + 126 - 22,
          child: SizedBox.square(
            dimension: 44,
            child: CustomPaint(
              painter: _LinkPainter(
                sync: sync,
                pause: model.pause,
                pulse: model.ping,
                palette: palette,
              ),
            ),
          ),
        ),
        if (back > 0)
          Positioned(
            right: 1120 - 960,
            top: 558,
            child: Opacity(
              opacity: back,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${words.physical} ${model.physical.width.round()}×${model.physical.height.round()}',
                    style: stageText(
                      context,
                      14,
                      palette.ink,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    words.moved,
                    style: stageText(context, 12.5, palette.inkSoft),
                  ),
                ],
              ),
            ),
          ),
        ..._lines(context),
      ],
    );
  }
}

extension on _Labels {
  /// The line at the bottom, fading into the one before it.
  List<Widget> _lines(BuildContext context) {
    final lines = model.lines;
    final now = model.now;
    final at = lines.lastIndexWhere((line) => line.at <= now);
    if (at < 0) return const [];
    final line = lines[at];
    // The old line goes out, then the new one comes in.
    final t = at == 0 && line.at == Duration.zero
        ? 1.0
        : ((now - line.at).inMicroseconds / 400000).clamp(0.0, 1.0);
    final out = (1 - t * 2).clamp(0.0, 1.0);
    final fade = (t * 2 - 1).clamp(0.0, 1.0);
    Widget pill(({Duration at, String text, bool strong}) line, double opacity) => Positioned(
      left: 0,
      right: 0,
      top: 630,
      child: Opacity(
        opacity: opacity,
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: line.strong
                  ? (palette.dark ? const Color(0xE60A1226) : const Color(0xF212214A))
                  : (palette.dark ? const Color(0x990A1226) : const Color(0xB312214A)),
              borderRadius: BorderRadius.circular(99),
              boxShadow: const [
                BoxShadow(color: Color(0x33101C3C), blurRadius: 18, offset: Offset(0, 6)),
              ],
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: line.strong ? 26 : 22, vertical: 10),
              child: Text(
                line.text,
                style: stageText(
                  context,
                  line.strong ? 24 : 19,
                  Colors.white,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return [
      if (at > 0 && out > 0) pill(lines[at - 1], out),
      if (fade > 0) pill(line, fade),
    ];
  }

  /// Marks the bars of the picture while the window is wider than the screen.
  List<Widget> _blackBars(BuildContext context) {
    final area = model.area.value * kShellScale;
    final physical = model.physical;
    if (physical.isEmpty) return const [];
    final bar = (area.width - area.height * physical.width / physical.height) / 2;
    if (bar < 8) return const [];
    final top = kAreaOrigin.dy + area.height;
    Widget mark(double centre) => Positioned(
      left: centre - 40,
      width: 80,
      top: top,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 1.6, height: 12, color: palette.amber),
          DecoratedBox(
            decoration: BoxDecoration(
              color: palette.amber,
              borderRadius: BorderRadius.circular(99),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
              child: Text(
                words.blackBar,
                style: stageText(context, 12.5, Colors.white, weight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
    return [
      mark(kAreaOrigin.dx + bar / 2),
      mark(kAreaOrigin.dx + area.width - bar / 2),
    ];
  }
}

/// "Window 1600×900": a label, a dot that says whether the sizes agree, and the
/// size in pixels.
class _SizeChip extends StatelessWidget {
  const _SizeChip({
    required this.label,
    required this.size,
    required this.dot,
    required this.ink,
    required this.palette,
  });

  final String label;
  final Size size;
  final Color dot;
  final Color ink;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: palette.chip,
      borderRadius: BorderRadius.circular(99),
      border: Border.all(color: palette.chipEdge),
      boxShadow: const [
        BoxShadow(
          color: Color(0x1A101C3C),
          blurRadius: 8,
          offset: Offset(0, 2),
        ),
      ],
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(11, 5, 14, 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: stageText(
              context,
              15,
              palette.dark ? palette.inkSoft : const Color(0xFF3A4660),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${size.width.round()}×${size.height.round()}',
            style: stageText(context, 16, ink, weight: FontWeight.w700),
          ),
        ],
      ),
    ),
  );
}

/// The mark between the sides: unequal sizes with the pause running before the
/// screen follows, or equal sizes.
class _LinkPainter extends CustomPainter {
  _LinkPainter({
    required this.sync,
    required this.pause,
    required this.pulse,
    required this.palette,
  });

  final bool sync;
  final double pause;
  final double pulse;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final color = sync ? palette.green : palette.amber;
    final disc = Paint()..color = palette.dark ? const Color(0xE61A2440) : Colors.white;
    canvas.drawCircle(
      c + const Offset(0, 2),
      size.width / 2 - 3,
      Paint()
        ..color = const Color(0x2A101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(c, size.width / 2 - 3, disc);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: 0.28);
    final rect = Rect.fromCircle(center: c, radius: size.width / 2 - 3);
    canvas.drawArc(rect, 0, math.pi * 2, false, ring);
    if (pause > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * pause,
        false,
        ring..color = color,
      );
    } else if (sync) {
      canvas.drawArc(rect, 0, math.pi * 2, false, ring..color = color);
    }
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..color = sync ? palette.greenInk : palette.amberInk;
    const half = 7.0;
    canvas
      ..drawLine(
        c + const Offset(-half, -3.6),
        c + const Offset(half, -3.6),
        line,
      )
      ..drawLine(
        c + const Offset(-half, 3.6),
        c + const Offset(half, 3.6),
        line,
      );
    if (!sync) {
      canvas.drawLine(c + const Offset(-4, 9), c + const Offset(4, -9), line);
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) =>
      old.sync != sync ||
      old.pause != pause ||
      old.pulse != pulse ||
      old.palette.dark != palette.dark;
}

/// The screens of the controlled Mac: its physical one, which steps back when
/// the match comes, and the new one the size of the window.
class _HostPainter extends CustomPainter {
  _HostPainter(this.model, this.palette, this.words) : super(repaint: model);

  final SplitStageModel model;
  final StagePalette palette;
  final SplitWords words;

  static const _thumbnail = Rect.fromLTWH(970, 548, 100, 62.5);

  @override
  void paint(Canvas canvas, Size size) {
    _physical(canvas);
    if (model.matched != null) _virtual(canvas);
  }

  void _physical(Canvas canvas) {
    final screen = model.physicalRect;
    if (screen.isEmpty) return;
    final back = model.stepBack;
    final at = Offset.lerp(screen.topLeft, _thumbnail.topLeft, back)!;
    final scale = ui.lerpDouble(1, _thumbnail.width / screen.width, back)!;
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(scale);
    final local = Offset.zero & screen.size;
    final bezel = RRect.fromRectAndRadius(
      local.inflate(6),
      const Radius.circular(10),
    );
    final alpha = ui.lerpDouble(1, 0.62, back)!;
    // Shadow on the desk.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(local.center.dx, local.bottom + 36),
        width: local.width * 0.5,
        height: 10,
      ),
      Paint()
        ..color = const Color(0x40101C3C).withValues(alpha: 0.25 * alpha)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.saveLayer(
      local.inflate(60),
      Paint()..color = Colors.white.withValues(alpha: alpha),
    );
    // Neck and foot.
    final neck = Path()
      ..moveTo(local.center.dx - 22, local.bottom + 5)
      ..lineTo(local.center.dx + 22, local.bottom + 5)
      ..lineTo(local.center.dx + 30, local.bottom + 30)
      ..lineTo(local.center.dx - 30, local.bottom + 30)
      ..close();
    canvas.drawPath(
      neck,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(local.center.dx - 30, 0),
          Offset(local.center.dx + 30, 0),
          const [Color(0xFFB9BFCC), Color(0xFFE9ECF2), Color(0xFFAEB5C3)],
          const [0, 0.5, 1],
        ),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(local.center.dx, local.bottom + 31),
          width: 124,
          height: 7,
        ),
        const Radius.circular(3.5),
      ),
      Paint()..color = const Color(0xFFC4CAD6),
    );
    // Body and the picture.
    canvas.drawRRect(bezel, Paint()..color = palette.bezel);
    canvas.drawRRect(
      bezel,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x33FFFFFF),
    );
    final picture = model.physicalImage;
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(local, const Radius.circular(4)));
    if (picture != null) {
      _cover(canvas, picture, local);
    } else {
      canvas.drawRect(local, Paint()..color = const Color(0xFF222733));
    }
    canvas.restore();
    canvas.restore();
    canvas.restore();
  }

  void _virtual(Canvas canvas) {
    final appear = model.appear;
    final rect = model.hostRect;
    if (rect.isEmpty || appear <= 0) return;
    final accent = palette.accent;
    final ping = model.ping;
    if (ping < 1) {
      final grow = Curves.easeOut.transform(ping);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.inflate(8 + 30 * grow),
          Radius.circular(14 + 20 * grow),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 * (1 - grow) + 0.6
          ..color = accent.withValues(alpha: 0.55 * (1 - grow)),
      );
    }
    final pop = 0.9 + 0.1 * appear;
    canvas
      ..save()
      ..translate(rect.center.dx, rect.center.dy)
      ..scale(pop)
      ..translate(-rect.center.dx, -rect.center.dy);
    canvas.saveLayer(
      rect.inflate(40),
      Paint()
        ..color = Colors.white.withValues(
          alpha: (appear * 1.6).clamp(0.0, 1.0),
        ),
    );
    final body = RRect.fromRectAndRadius(
      rect.inflate(4),
      const Radius.circular(8),
    );
    canvas.drawRRect(
      body,
      Paint()
        ..color = accent.withValues(alpha: 0.5)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    canvas.drawRRect(
      body,
      Paint()..color = palette.dark ? const Color(0xFF0F1320) : Colors.white,
    );
    final image = model.hostImage;
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(5)));
    if (image != null) {
      // The content keeps its scale while the screen is resized, and is laid
      // out again for the new size; what the screen has not reached yet is cut.
      canvas.drawRect(rect, Paint()..color = const Color(0xFFECEEF3));
      final per = kSplitScale * (model.matched?.width ?? image.width) / image.width;
      final shown = Size(image.width * per, image.height * per);
      canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
        Rect.fromCenter(center: rect.center, width: shown.width, height: shown.height),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..isAntiAlias = true,
      );
    } else {
      canvas.drawRect(rect, Paint()..color = const Color(0xFF222733));
    }
    canvas.restore();
    canvas.drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..color = accent,
    );
    _dashed(
      canvas,
      Path()..addRRect(
        RRect.fromRectAndRadius(rect.inflate(9), const Radius.circular(12)),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = accent.withValues(alpha: 0.75),
    );
    canvas.restore();
    canvas.restore();
  }

  /// Draws [image] over [target] without distorting it, cutting what overflows.
  static void _cover(Canvas canvas, ui.Image image, Rect target) {
    final source = Size(image.width.toDouble(), image.height.toDouble());
    final scale = math.max(
      target.width / source.width,
      target.height / source.height,
    );
    final cut = Rect.fromCenter(
      center: Offset(source.width / 2, source.height / 2),
      width: target.width / scale,
      height: target.height / scale,
    );
    canvas.drawImageRect(
      image,
      cut,
      target,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..isAntiAlias = true,
    );
  }

  static void _dashed(Canvas canvas, Path path, Paint paint) {
    for (final metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 11) {
        canvas.drawPath(
          metric.extractPath(at, math.min(at + 6, metric.length)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HostPainter old) => true;
}
