import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/video_geometry.dart';
import 'collaboration_live.dart';
import 'participant_avatar.dart';
import 'participant_style.dart';

/// Most of a pointer's way to where it was last reported that is covered in
/// 45 ms: it is how a sample every 33 ms becomes a smooth glide.
const Duration _glideTime = Duration(milliseconds: 45);

/// The opacity of a pointer that has been still for [still].
double pointerOpacity(Duration still) {
  if (still <= CollaborationLive.pointerIdle) return 1;
  final over = still - CollaborationLive.pointerIdle;
  if (over >= CollaborationLive.pointerFade) return 0;
  return 1 - over.inMicroseconds / CollaborationLive.pointerFade.inMicroseconds;
}

/// The name on a small coloured plate, as it hangs next to a pointer or a
/// cursor and appears in a ripple. Small, with an outline of the picture's
/// light, so that it reads over any picture and covers little of it.
class NameFlag extends StatelessWidget {
  const NameFlag({super.key, required this.text, required this.style, this.icon});

  final String text;
  final ParticipantStyle style;
  final IconData? icon;

  static const double maxWidth = 168;

  static TextStyle _textStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.labelSmall!.copyWith(fontSize: 11, fontWeight: FontWeight.w600, height: 1.2);

  /// The size a flag with [text] takes, to place it clear of an edge.
  static Size measure(BuildContext context, String text, {bool icon = false}) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _textStyle(context)),
      maxLines: 1,
      textDirection: Directionality.of(context),
    )..layout();
    final width = math.min(maxWidth, painter.width + 14 + (icon ? 14 : 0));
    final size = Size(width, painter.height + 6);
    painter.dispose();
    return size;
  }

  @override
  Widget build(BuildContext context) {
    final label = _textStyle(context).copyWith(color: style.onFill);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: style.fill.withValues(alpha: 0.94),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: Colors.white.withValues(alpha: 0.7), width: 1),
          boxShadow: const [
            BoxShadow(color: Color(0x40000000), blurRadius: 5, offset: Offset(0, 1)),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 11, color: style.onFill),
                const SizedBox(width: 3),
              ],
              Flexible(
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: label),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paints one arrow pointer, tip at the origin.
class _ArrowPainter extends CustomPainter {
  const _ArrowPainter(this.fill, this.scale);

  final Color fill;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final path = cursorArrowPath(scale);
    canvas
      ..drawShadow(path.shift(const Offset(0.6, 1)), const Color(0xFF000000), 2.5, false)
      ..drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeJoin = StrokeJoin.round,
      )
      ..drawPath(path, Paint()..color = fill);
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => old.fill != fill || old.scale != scale;
}

/// Where a pointer is drawn: smoothed between the samples that arrive.
class _Glide {
  _Glide(this.x, this.y, this.displayId);

  double x;
  double y;
  int displayId;
}

/// The pointers of the other people over one picture: an arrow in the colour of
/// each person, with the name next to it, gliding between the positions that
/// arrive and fading away after three motionless seconds. A pointer that is on
/// a display this picture does not show is told about at the edge of the picture
/// instead.
class RemotePointersLayer extends StatefulWidget {
  const RemotePointersLayer({
    super.key,
    required this.live,
    required this.layout,
    required this.displayId,
    this.displays = const [],
    this.edgeHints = true,
  });

  final CollaborationLive live;

  /// Where the picture of the display lies in this layer.
  final VideoLayout layout;

  /// The display this picture shows.
  final int? displayId;

  /// The displays of the other computer, to tell where a pointer on another
  /// display is.
  final List<RemoteDisplay> displays;

  /// Whether pointers on other displays are told about here.
  final bool edgeHints;

  @override
  State<RemotePointersLayer> createState() => _RemotePointersLayerState();
}

class _RemotePointersLayerState extends State<RemotePointersLayer>
    with SingleTickerProviderStateMixin {
  final Map<int, _Glide> _glides = {};
  late final Ticker _ticker;
  Duration? _last;
  Timer? _wake;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    widget.live.pointerChanges.addListener(_onPointers);
    widget.live.addListener(_onRoster);
    if (widget.live.pointers.isNotEmpty) unawaited(_ticker.start());
  }

  @override
  void didUpdateWidget(RemotePointersLayer old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) {
      old.live.pointerChanges.removeListener(_onPointers);
      old.live.removeListener(_onRoster);
      widget.live.pointerChanges.addListener(_onPointers);
      widget.live.addListener(_onRoster);
      _glides.clear();
    }
  }

  @override
  void dispose() {
    widget.live.pointerChanges.removeListener(_onPointers);
    widget.live.removeListener(_onRoster);
    _wake?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  /// People came or went: what is drawn follows.
  void _onRoster() {
    if (mounted) setState(() {});
  }

  void _onPointers() {
    if (!mounted) return;
    _wake?.cancel();
    if (!_ticker.isActive) {
      _last = null;
      unawaited(_ticker.start());
    }
    setState(() {});
  }

  void _tick(Duration elapsed) {
    final before = _last;
    final dt = before == null ? Duration.zero : elapsed - before;
    _last = elapsed;
    final live = widget.live;
    final now = live.now();
    final follow = 1 - math.exp(-dt.inMicroseconds / _glideTime.inMicroseconds);
    var moving = false;
    Duration? soonest;
    for (final track in live.pointers) {
      final target = track.point;
      final glide = _glides[track.participantId];
      if (glide == null || glide.displayId != target.displayId) {
        // First sight, or another display: there is no way to glide there.
        _glides[track.participantId] = _Glide(target.x, target.y, target.displayId);
      } else {
        final dx = target.x - glide.x;
        final dy = target.y - glide.y;
        if (dx.abs() < 0.0004 && dy.abs() < 0.0004) {
          glide
            ..x = target.x
            ..y = target.y;
        } else {
          glide
            ..x += dx * follow
            ..y += dy * follow;
          moving = true;
        }
      }
      if (live.isSignalling(track.participantId)) moving = true;
      final still = now - track.movedAt;
      if (still < CollaborationLive.pointerIdle) {
        final left = CollaborationLive.pointerIdle - still;
        if (soonest == null || left < soonest) soonest = left;
      } else if (pointerOpacity(still) > 0) {
        moving = true;
      }
    }
    _glides.removeWhere((id, _) => live.pointers.every((t) => t.participantId != id));
    if (mounted) setState(() {});
    if (moving) return;
    // At rest: nothing to draw until a pointer moves again or one starts to fade.
    _ticker.stop();
    _last = null;
    if (soonest != null) {
      _wake = Timer(soonest, () {
        if (mounted) _onPointers();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.live;
    final layout = widget.layout;
    if (!live.multi || layout.picture.isEmpty) return const SizedBox.shrink();
    final l = context.l10n;
    final now = live.now();
    final here = <Widget>[];
    final away = <(CollaborationParticipant, int)>[];
    for (final track in live.pointers) {
      final person = live.state.byId(track.participantId);
      if (person == null) continue;
      final opacity = pointerOpacity(now - track.movedAt);
      if (opacity <= 0) continue;
      final target = track.point;
      if (target.displayId != widget.displayId) {
        away.add((person, target.displayId));
        continue;
      }
      final glide = _glides[track.participantId] ?? _Glide(target.x, target.y, target.displayId);
      final at =
          layout.picture.topLeft +
          Offset(glide.x * layout.picture.width, glide.y * layout.picture.height);
      here.add(
        _PointerFlag(
          key: ValueKey('collab-pointer-${person.id}'),
          at: at,
          opacity: opacity,
          // Its ripple carries the name while there is one.
          name: live.isSignalling(person.id) ? null : participantName(l, person),
          style: ParticipantStyle.of(context, person),
          bounds: layout.canvas,
        ),
      );
    }
    final hints = widget.edgeHints ? _edgeHints(context, away) : const <Widget>[];
    if (here.isEmpty && hints.isEmpty) return const SizedBox.shrink();
    // Drawn for the eye; what changes is told in words elsewhere.
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Stack(clipBehavior: Clip.none, children: [...here, ...hints]),
      ),
    );
  }

  /// The little notes at the picture's edge for pointers on other displays,
  /// each on the side the other display lies.
  List<Widget> _edgeHints(BuildContext context, List<(CollaborationParticipant, int)> away) {
    if (away.isEmpty) return const [];
    final l = context.l10n;
    final displays = widget.displays;
    final shown = displays.where((d) => d.id == widget.displayId).firstOrNull;
    final picture = widget.layout.picture;
    final perSide = <_Side, int>{};
    final hints = <Widget>[];
    for (final (person, displayId) in away) {
      final index = displays.indexWhere((d) => d.id == displayId);
      if (index < 0) continue;
      final side = _sideOf(shown, displays[index]);
      final slot = perSide.update(side, (n) => n + 1, ifAbsent: () => 0);
      hints.add(
        _EdgeHint(
          key: ValueKey('collab-edge-${person.id}'),
          side: side,
          slot: slot,
          picture: picture,
          text: l.collabPointerOnDisplay(participantName(l, person), index + 1),
          style: ParticipantStyle.of(context, person),
        ),
      );
    }
    return hints;
  }

  static _Side _sideOf(RemoteDisplay? from, RemoteDisplay to) {
    if (from == null) return _Side.right;
    final dx = (to.x + to.width / 2) - (from.x + from.width / 2);
    final dy = (to.y + to.height / 2) - (from.y + from.height / 2);
    if (dx.abs() * from.height >= dy.abs() * from.width) {
      return dx >= 0 ? _Side.right : _Side.left;
    }
    return dy >= 0 ? _Side.bottom : _Side.top;
  }
}

enum _Side { left, right, top, bottom }

/// "Mia on display 2", at the edge of the picture on the side of that display.
class _EdgeHint extends StatelessWidget {
  const _EdgeHint({
    super.key,
    required this.side,
    required this.slot,
    required this.picture,
    required this.text,
    required this.style,
  });

  final _Side side;
  final int slot;
  final Rect picture;
  final String text;
  final ParticipantStyle style;

  @override
  Widget build(BuildContext context) {
    final icon = switch (side) {
      _Side.left => Icons.arrow_back_rounded,
      _Side.right => Icons.arrow_forward_rounded,
      _Side.top => Icons.arrow_upward_rounded,
      _Side.bottom => Icons.arrow_downward_rounded,
    };
    final flag = NameFlag(text: text, style: style, icon: icon);
    const gap = 10.0;
    final offset = slot * 26.0;
    return switch (side) {
      _Side.left => Positioned(
        left: picture.left + gap,
        top: picture.center.dy - 10 + offset,
        child: flag,
      ),
      _Side.right => Positioned(
        right: null,
        left: picture.right - gap,
        top: picture.center.dy - 10 + offset,
        child: FractionalTranslation(translation: const Offset(-1, 0), child: flag),
      ),
      _Side.top => Positioned(
        left: picture.center.dx,
        top: picture.top + gap + offset,
        child: FractionalTranslation(translation: const Offset(-0.5, 0), child: flag),
      ),
      _Side.bottom => Positioned(
        left: picture.center.dx,
        top: picture.bottom - gap - offset,
        child: FractionalTranslation(translation: const Offset(-0.5, -1), child: flag),
      ),
    };
  }
}

/// One pointer: the arrow and, hanging off it, the name.
class _PointerFlag extends StatelessWidget {
  const _PointerFlag({
    super.key,
    required this.at,
    required this.opacity,
    required this.name,
    required this.style,
    required this.bounds,
  });

  final Offset at;
  final double opacity;

  /// The name next to the arrow; none while a ripple says it.
  final String? name;
  final ParticipantStyle style;

  /// The area the pointer may be drawn in, to keep the name inside it.
  final Size bounds;

  static const double _scale = 1.1;

  @override
  Widget build(BuildContext context) {
    final flag = NameFlag.measure(context, name ?? '');
    // Hangs to the left or above where the right or lower edge is near.
    final left = at.dx + 13 + flag.width > bounds.width && at.dx - 10 - flag.width >= 0;
    final up = at.dy + 17 + flag.height > bounds.height && at.dy - 12 - flag.height >= 0;
    return Positioned(
      left: at.dx,
      top: at.dy,
      child: Opacity(
        opacity: opacity,
        child: SizedBox.square(
          dimension: 0,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              CustomPaint(
                size: const Size(12 * _scale, 19.5 * _scale),
                painter: _ArrowPainter(style.fill, _scale),
              ),
              if (name != null)
                Positioned(
                  left: left ? null : 13,
                  right: left ? 10 : null,
                  top: up ? null : 17,
                  bottom: up ? 12 : null,
                  child: NameFlag(text: name!, style: style),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Signals that people make with a click: two rings that spread from the spot,
/// in the colour of the person, with the name below, for about eight tenths of
/// a second. Where the system asks for less motion, a still ring that fades.
class SignalRipples extends StatefulWidget {
  const SignalRipples({
    super.key,
    required this.live,
    required this.layout,
    required this.displayId,
  });

  final CollaborationLive live;
  final VideoLayout layout;
  final int? displayId;

  /// How long a ripple lasts.
  static const Duration duration = CollaborationLive.signalTime;

  @override
  State<SignalRipples> createState() => _SignalRipplesState();
}

class _RippleEntry {
  _RippleEntry(this.serial, this.person, this.point);

  final int serial;
  final CollaborationParticipant person;
  final CollaborationPoint point;
}

class _SignalRipplesState extends State<SignalRipples> {
  final List<_RippleEntry> _active = [];
  StreamSubscription<CollaborationPointer>? _sub;
  int _serial = 0;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(SignalRipples old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) {
      unawaited(_sub?.cancel());
      _active.clear();
      _listen();
    }
  }

  void _listen() {
    _sub = widget.live.signals.listen((signal) {
      final point = signal.point;
      final person = widget.live.state.byId(signal.participantId);
      if (point == null || person == null || !mounted) return;
      if (point.displayId != widget.displayId || !widget.live.multi) return;
      setState(() {
        _active.add(_RippleEntry(++_serial, person, point));
        if (_active.length > 10) _active.removeAt(0);
      });
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _done(int serial) {
    if (mounted) setState(() => _active.removeWhere((e) => e.serial == serial));
  }

  @override
  Widget build(BuildContext context) {
    final picture = widget.layout.picture;
    if (_active.isEmpty || picture.isEmpty) return const SizedBox.shrink();
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final entry in _active)
              Positioned(
                left: picture.left + entry.point.x * picture.width,
                top: picture.top + entry.point.y * picture.height,
                child: _Ripple(
                  key: ValueKey('collab-ripple-${entry.serial}'),
                  person: entry.person,
                  calm: calm,
                  onDone: () => _done(entry.serial),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Ripple extends StatefulWidget {
  const _Ripple({super.key, required this.person, required this.calm, required this.onDone});

  final CollaborationParticipant person;
  final bool calm;
  final VoidCallback onDone;

  @override
  State<_Ripple> createState() => _RippleState();
}

class _RippleState extends State<_Ripple> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: SignalRipples.duration,
  );

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((status) {
      if (status == AnimationStatus.completed) widget.onDone();
    });
    unawaited(_c.forward());
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = ParticipantStyle.of(context, widget.person);
    final name = participantName(context.l10n, widget.person);
    return SizedBox.square(
      dimension: 0,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          // The name comes in quickly and goes before the rings do.
          final label = t < 0.12 ? t / 0.12 : (t > 0.72 ? (1 - t) / 0.28 : 1.0);
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: -60,
                top: -60,
                child: CustomPaint(
                  // Tells a still ring from spreading ones.
                  key: ValueKey(widget.calm ? 'ripple-still' : 'ripple-rings'),
                  size: const Size(120, 120),
                  painter: _RipplePainter(progress: t, color: style.fill, calm: widget.calm),
                ),
              ),
              Positioned(
                left: -NameFlag.maxWidth / 2,
                top: 30,
                width: NameFlag.maxWidth,
                child: Center(
                  child: Opacity(
                    opacity: label.clamp(0.0, 1.0),
                    child: NameFlag(text: name, style: style),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RipplePainter extends CustomPainter {
  const _RipplePainter({required this.progress, required this.color, required this.calm});

  final double progress;
  final Color color;
  final bool calm;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    void ring(double t, double from, double to) {
      if (t <= 0 || t >= 1) return;
      final eased = Curves.easeOutCubic.transform(t);
      final radius = calm ? to * 0.62 : from + (to - from) * eased;
      final alpha = math.pow(1 - t, 1.3).toDouble();
      final width = calm ? 3.0 : 3.2 - 1.8 * eased;
      // A light line under the colour keeps it visible on a dark picture.
      canvas
        ..drawCircle(
          center,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width + 2
            ..color = Colors.white.withValues(alpha: 0.55 * alpha),
        )
        ..drawCircle(
          center,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..color = color.withValues(alpha: alpha),
        );
    }

    if (calm) {
      ring(progress, 0, 40);
      return;
    }
    ring(progress, 5, 56);
    ring((progress - 0.2) / 0.8, 5, 40);
    if (progress < 0.3) {
      final dot = 1 - progress / 0.3;
      canvas.drawCircle(center, 4.5 * dot + 1.5, Paint()..color = color.withValues(alpha: dot));
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.progress != progress || old.color != color || old.calm != calm;
}

/// The name of whoever operates, next to the real cursor in the picture while
/// somebody other than this viewer has the mouse, so that it is clear whose
/// cursor it is. It follows the cursor and is not drawn while this viewer is
/// the one operating.
class CollaborationCursorTag extends StatelessWidget {
  const CollaborationCursorTag({
    super.key,
    required this.live,
    required this.layout,
    required this.cursor,
    this.external,
    this.displayId,
  });

  final CollaborationLive live;
  final VideoLayout layout;
  final ValueListenable<RemoteCursor> cursor;

  /// Where the cursor is drawn when only a move by somebody else is: the
  /// cursor of a session with cursor follow is drawn there and nowhere else.
  final ValueListenable<Offset?>? external;

  /// The display this picture shows; a cursor on another one gets no tag.
  final int? displayId;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: ListenableBuilder(
          listenable: Listenable.merge([live, cursor, external]),
          builder: (context, _) {
            final operator = live.state.holder;
            final c = cursor.value;
            final where = external == null ? c.position : external!.value;
            final onThisDisplay =
                displayId == null || c.displayId == null || c.displayId == displayId;
            if (!live.spectating ||
                operator == null ||
                !c.visible ||
                where == null ||
                !onThisDisplay ||
                layout.picture.isEmpty) {
              return const SizedBox.shrink();
            }
            final l = context.l10n;
            final name = participantName(l, operator);
            final flag = NameFlag.measure(context, name);
            final at = layout.toCanvas(where);
            final flip =
                at.dx + 15 + flag.width > layout.canvas.width && at.dx - 6 - flag.width >= 0;
            final up =
                at.dy + 19 + flag.height > layout.canvas.height && at.dy - 6 - flag.height >= 0;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: flip ? null : at.dx + 15,
                  right: flip ? layout.canvas.width - at.dx + 6 : null,
                  top: up ? null : at.dy + 19,
                  bottom: up ? layout.canvas.height - at.dy + 6 : null,
                  child: AnimatedSwitcher(
                    duration: KdTokens.fast,
                    child: NameFlag(
                      key: ValueKey('collab-cursor-tag-${operator.id}'),
                      text: name,
                      style: ParticipantStyle.of(context, operator),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
