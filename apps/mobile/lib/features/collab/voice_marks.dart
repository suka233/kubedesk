import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

/// The marks of a voice call on a participant: who is talking, who is muted.
/// Every place of the phone that shows people (the bar, the list, the cards) draws
/// them with the pieces here, so that the same person looks the same everywhere.

/// Whether motion should be left out: the system asked for fewer animations.
bool calmMotion(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// How a participant stands in the call.
enum VoiceMark {
  /// Not in the call.
  none,

  /// In the call and listening, or talking quietly.
  live,

  /// In the call with the microphone off.
  muted,
}

extension ParticipantVoice on CollaborationParticipant {
  /// The mark that goes with the participant's voice state.
  VoiceMark get voiceMark => !inVoice
      ? VoiceMark.none
      : voiceMuted
      ? VoiceMark.muted
      : VoiceMark.live;

  /// Talking right now: in the call, not muted, and loud enough.
  bool get talking => inVoice && !voiceMuted && speaking;
}

/// A soft ring round an avatar while its person talks.
///
/// The ring breathes slowly: no level is read from the call, only "talking or
/// not", so the movement is a calm pulse and not a meter. With fewer animations
/// asked for, it is a still, thin ring.
///
/// It paints at most [reach] outside the avatar's own circle, [diameter].
class SpeakingHalo extends StatefulWidget {
  const SpeakingHalo({super.key, required this.color, required this.diameter, this.reach = 4});

  final Color color;

  /// Diameter of the circle it surrounds.
  final double diameter;

  /// How far outside the circle the glow gets at its widest.
  final double reach;

  @override
  State<SpeakingHalo> createState() => _SpeakingHaloState();
}

class _SpeakingHaloState extends State<SpeakingHalo> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  bool _calm = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final calm = calmMotion(context);
    if (calm == _calm && (calm || _controller.isAnimating)) return;
    _calm = calm;
    if (calm) {
      _controller.stop();
    } else {
      unawaited(_controller.repeat(reverse: true));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            key: const ValueKey('speaking-halo'),
            size: Size.square(widget.diameter),
            painter: _HaloPainter(
              color: widget.color,
              diameter: widget.diameter,
              reach: widget.reach,
              phase: _calm ? null : Curves.easeInOut.transform(_controller.value),
            ),
          ),
        ),
      ),
    ),
  );
}

class _HaloPainter extends CustomPainter {
  const _HaloPainter({
    required this.color,
    required this.diameter,
    required this.reach,
    required this.phase,
  });

  final Color color;
  final double diameter;
  final double reach;

  /// 0 to 1 through the breath; null for the still ring.
  final double? phase;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = diameter / 2;
    final phase = this.phase;
    if (phase == null) {
      canvas.drawCircle(
        centre,
        radius + 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withValues(alpha: 0.9),
      );
      return;
    }
    canvas
      ..drawCircle(
        centre,
        radius + 1 + (reach - 1) * phase,
        Paint()..color = color.withValues(alpha: 0.34 - 0.2 * phase),
      )
      ..drawCircle(
        centre,
        radius + 1.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withValues(alpha: 0.85),
      );
  }

  @override
  bool shouldRepaint(_HaloPainter old) =>
      old.color != color || old.diameter != diameter || old.reach != reach || old.phase != phase;
}

/// The small round badge on the corner of an avatar: a microphone struck
/// through for somebody who is muted. Not red, because red means an error.
class VoiceMicBadge extends StatelessWidget {
  const VoiceMicBadge({super.key, required this.size, this.surface});

  /// Diameter of the badge.
  final double size;

  /// The colour behind the avatar, which the gap round the badge is drawn in.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      key: const ValueKey('voice-badge-muted'),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: t.surfaceSunken,
        border: Border.all(color: surface ?? t.surfaceRaised, width: 1.5),
      ),
      child: Icon(Icons.mic_off_rounded, size: size * 0.64, color: t.textSecondary),
    );
  }
}

/// Three little bars that sway while somebody talks, and stand still, short,
/// when they do not or when fewer animations are asked for.
class VoiceWave extends StatefulWidget {
  const VoiceWave({super.key, required this.active, this.color, this.size = 14});

  final bool active;
  final Color? color;

  /// Height of the tallest bar.
  final double size;

  @override
  State<VoiceWave> createState() => _VoiceWaveState();
}

class _VoiceWaveState extends State<VoiceWave> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _moving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(VoiceWave old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final moving = widget.active && !calmMotion(context);
    if (moving == _moving) return;
    _moving = moving;
    if (moving) {
      unawaited(_controller.repeat());
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.kd.success;
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => CustomPaint(
          key: const ValueKey('voice-wave'),
          size: Size(widget.size, widget.size),
          painter: _WavePainter(
            color: color,
            active: widget.active,
            phase: _moving ? _controller.value : 0,
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter({required this.color, required this.active, required this.phase});

  final Color color;
  final bool active;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = size.width / 5;
    final paint = Paint()
      ..color = active ? color : color.withValues(alpha: 0.5)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = bar;
    for (var i = 0; i < 3; i++) {
      // A still wave has the middle bar tallest; a moving one sways, each bar
      // a third of a breath behind the one before.
      final still = i == 1 ? 0.78 : 0.45;
      final swing = 0.5 + 0.5 * math.sin((phase + i / 3) * 2 * math.pi);
      final fraction = active && phase != 0 ? 0.3 + 0.7 * swing : still;
      final height = size.height * fraction;
      final x = bar * (0.5 + i * 2);
      canvas.drawLine(
        Offset(x, (size.height - height) / 2),
        Offset(x, (size.height + height) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.color != color || old.active != active || old.phase != phase;
}
