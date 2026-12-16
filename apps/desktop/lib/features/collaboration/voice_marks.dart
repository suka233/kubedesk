import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'participant_style.dart';

/// The marks of a voice call on a participant: who is talking, who is muted.
/// Every place that shows people (toolbar avatars, the roster, the cards of the
/// computer that is controlled) draws them with the pieces here, so that the
/// same person looks the same everywhere.

/// Whether motion should be left out: the system asked for fewer animations.
bool calmMotion(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// How this participant stands in the call.
enum VoiceMark {
  /// Not in the call.
  none,

  /// In the call and listening, or talking quietly.
  live,

  /// In the call with the microphone off.
  muted,
}

/// What a participant's voice state is called, or null for somebody who is not
/// in the call.
String? voiceStateText(AppLocalizations l, CollaborationParticipant person) =>
    switch (person.voiceMark) {
      VoiceMark.none => null,
      VoiceMark.muted => l.voiceGroupMuted,
      VoiceMark.live => person.talking ? l.voiceGroupTalking : l.voiceGroupInCall,
    };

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

/// The people of [state] who are in the call, in the order of the roster; the
/// person at the computer comes last. Empty while there is no call.
extension VoiceRoster on CollaborationState {
  List<CollaborationParticipant> get inCall => [
    for (final p in ordered)
      if (p.inVoice) p,
    for (final p in participants)
      if (p.kind == CollaborationParticipantKind.local && p.inVoice) p,
  ];

  /// This viewer is in the call.
  bool get iAmInCall => self?.inVoice ?? false;

  /// The person at the controlled computer is in the call.
  bool get localInCall => byId(0)?.inVoice ?? false;

  /// Somebody is talking right now.
  bool get anyoneTalking => participants.any((p) => p.talking);
}

/// A soft ring round an avatar while its person talks.
///
/// The ring breathes slowly: no level is read from the call, only "talking or
/// not", so the movement is a calm pulse and not a meter. With fewer animations
/// asked for, it is a still, thin ring.
///
/// It paints at most [reach] outside the avatar's own circle, [diameter].
class SpeakingHalo extends StatefulWidget {
  const SpeakingHalo({super.key, required this.color, required this.diameter, this.reach = 3});

  final Color color;

  /// Diameter of the circle it surrounds.
  final double diameter;

  /// How far outside the circle the glow gets at its widest.
  final double reach;

  @override
  State<SpeakingHalo> createState() => _SpeakingHaloState();
}

class _SpeakingHaloState extends State<SpeakingHalo> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _calm = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  }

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
        child: CustomPaint(
          key: const ValueKey('speaking-halo'),
          size: Size.square(widget.diameter),
          painter: _HaloPainter(
            color: widget.color,
            diameter: widget.diameter,
            reach: widget.reach,
            breath: _calm ? null : _controller,
          ),
        ),
      ),
    ),
  );
}

/// Repaints with the breath and nothing else: a step does not build or lay out
/// anything, so the screen the halo sits on is not redrawn round it.
class _HaloPainter extends CustomPainter {
  _HaloPainter({
    required this.color,
    required this.diameter,
    required this.reach,
    required this.breath,
  }) : super(repaint: breath);

  final Color color;
  final double diameter;
  final double reach;

  /// 0 to 1 through the breath; null for the still ring.
  final Animation<double>? breath;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = diameter / 2;
    final breath = this.breath;
    if (breath == null) {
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
    final phase = Curves.easeInOut.transform(breath.value);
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
      old.color != color || old.diameter != diameter || old.reach != reach || old.breath != breath;
}

/// The voice state of a participant as an icon for a row: bars that sway while
/// talking, a microphone while in the call, a struck-through one while muted.
/// Nothing for somebody who is not in the call. It always takes the same room,
/// so a row does not shift when somebody starts to talk.
class VoiceStateIcon extends StatelessWidget {
  const VoiceStateIcon({super.key, required this.person});

  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final text = voiceStateText(context.l10n, person);
    if (text == null) return const SizedBox.shrink();
    final t = context.kd;
    final Widget icon = switch (person.voiceMark) {
      VoiceMark.muted => Icon(Icons.mic_off_rounded, size: 16, color: t.textSecondary),
      VoiceMark.live when person.talking => const VoiceWave(active: true, size: 14),
      _ => Icon(Icons.mic_rounded, size: 16, color: t.success),
    };
    return Tooltip(
      message: text,
      // The row says it with the rest of what it says.
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: SizedBox(
          key: ValueKey('voice-state-${person.voiceMark.name}${person.talking ? '-talking' : ''}'),
          width: 16,
          height: 16,
          child: Center(child: icon),
        ),
      ),
    );
  }
}

/// The small round badge on the corner of an avatar: a microphone struck
/// through for somebody who is muted. Not red, because red means an error.
class VoiceMicBadge extends StatelessWidget {
  const VoiceMicBadge({super.key, required this.size, this.surface, this.muted = true});

  /// Diameter of the badge.
  final double size;

  /// The colour behind the avatar, which the gap round the badge is drawn in.
  final Color? surface;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      key: ValueKey(muted ? 'voice-badge-muted' : 'voice-badge-live'),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: muted ? t.surfaceSunken : t.success,
        border: Border.all(color: surface ?? t.surfaceRaised, width: 1.5),
      ),
      child: Icon(
        muted ? Icons.mic_off_rounded : Icons.mic_rounded,
        size: size * 0.64,
        color: muted ? t.textSecondary : (t.isDark ? const Color(0xFF06241A) : Colors.white),
      ),
    );
  }
}

/// Three little bars that sway while somebody talks, and stand still, short,
/// when they do not or when fewer animations are asked for. For a row of the
/// roster or the toolbar button, where a ring does not fit.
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
  late final AnimationController _controller;
  bool _moving = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  }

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
      child: RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('voice-wave'),
          size: Size(widget.size, widget.size),
          painter: _WavePainter(
            color: color,
            active: widget.active,
            sway: _moving ? _controller : null,
          ),
        ),
      ),
    );
  }
}

/// Repaints with the sway and nothing else, like [_HaloPainter].
class _WavePainter extends CustomPainter {
  _WavePainter({required this.color, required this.active, required this.sway})
    : super(repaint: sway);

  final Color color;
  final bool active;

  /// 0 to 1 through the sway; null for the bars that stand still.
  final Animation<double>? sway;

  @override
  void paint(Canvas canvas, Size size) {
    final phase = sway?.value ?? 0;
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
      old.color != color || old.active != active || old.sway != sway;
}
