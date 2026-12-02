import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import 'participant_style.dart';
import 'voice_marks.dart';

/// The outline of an arrow pointer, with its tip at the origin, 12 by 19.5 at
/// scale one.
Path cursorArrowPath([double scale = 1]) {
  final path = Path()
    ..moveTo(0, 0)
    ..lineTo(0, 17)
    ..lineTo(4.2, 13.2)
    ..lineTo(7, 19.5)
    ..lineTo(9.6, 18.4)
    ..lineTo(6.8, 12.2)
    ..lineTo(12, 12.2)
    ..close();
  return scale == 1
      ? path
      : path.transform((Matrix4.identity()..scaleByDouble(scale, scale, 1, 1)).storage);
}

/// A small arrow, as the marker of "operating".
class _ArrowGlyph extends CustomPainter {
  const _ArrowGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.height / 19.5;
    final path = cursorArrowPath(scale).shift(Offset((size.width - 12 * scale) / 2, 0));
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ArrowGlyph old) => old.color != color;
}

/// The round picture of one participant: the first letter of the name on the
/// colour of the participant, a computer for the person at the controlled
/// computer, a robot for an agent.
///
/// While the participant is [operating] it has a ring of its colour and a
/// small arrow on its corner, so that "who has the mouse" can be told from
/// the colour alone as well. The ring is always reserved, so nothing moves
/// when it comes and goes.
///
/// While the participant talks in a call a soft halo breathes round the
/// picture, outside the ring (see [SpeakingHalo]); a participant who is in the
/// call with the microphone off has a struck-through microphone on the
/// opposite corner. Both come from what the participant reports, and neither
/// takes any room.
class ParticipantAvatar extends StatelessWidget {
  const ParticipantAvatar({
    super.key,
    required this.person,
    this.size = 24,
    this.operating = false,
    this.surface,
    this.isSelf = false,
    this.showVoice = true,
    this.muteBadge = true,
  });

  final CollaborationParticipant person;

  /// Diameter of the round picture, without the ring.
  final double size;
  final bool operating;

  /// The colour behind the avatar, which the gap of the ring is drawn in;
  /// the raised surface of the theme when null.
  final Color? surface;

  /// This avatar is the viewer's own: a second, thin ring inside the picture
  /// marks it, so that it can be found among the others without a word.
  final bool isSelf;

  /// Draw the marks of a voice call (the halo of talking, the muted microphone).
  final bool showVoice;

  /// Draw the badge of a muted microphone on the picture. A pile of avatars
  /// that overlap draws them itself, on top of all the pictures, so that no
  /// neighbour covers one.
  final bool muteBadge;

  /// Room the ring takes on each side.
  static const double ring = 3;

  /// Width and height of the avatar with its ring.
  static double extentOf(double size) => size + 2 * ring;

  /// Diameter of the corner badges of an avatar of [size].
  static double badgeOf(double size) => (size * 0.5).clamp(12.0, 18.0);

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final style = ParticipantStyle.of(context, person);
    final gap = surface ?? t.surfaceRaised;
    final extent = extentOf(size);
    final badge = badgeOf(size);
    final glyphSize = size * 0.5;
    final child = switch (person.kind) {
      CollaborationParticipantKind.local => Icon(
        Icons.computer_rounded,
        size: size * 0.56,
        color: style.onFill,
      ),
      CollaborationParticipantKind.agent => Icon(
        Icons.smart_toy_rounded,
        size: size * 0.58,
        color: style.onFill,
      ),
      CollaborationParticipantKind.remote => Text(
        participantInitial(person.displayName),
        style: Theme.of(context).textTheme.labelMedium!.copyWith(
          fontSize: size * 0.46,
          fontWeight: FontWeight.w700,
          height: 1,
          color: style.onFill,
        ),
      ),
    };
    return ExcludeSemantics(
      child: SizedBox(
        width: extent,
        height: extent,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            if (showVoice && person.talking)
              Positioned.fill(
                child: Center(
                  child: SpeakingHalo(
                    color: style.fill,
                    // Outside the ring of an operator, hugging the picture otherwise.
                    diameter: operating ? extent : size,
                    reach: 4,
                  ),
                ),
              ),
            if (operating)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: style.fill, width: 2),
                  ),
                ),
              ),
            Container(
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: style.fill,
              ),
              child: child,
            ),
            if (isSelf)
              Container(
                width: size - 5,
                height: size - 5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: style.onFill.withValues(alpha: 0.9), width: 1.2),
                ),
              ),
            if (showVoice && muteBadge && person.voiceMark == VoiceMark.muted)
              Positioned(
                left: -1,
                bottom: -1,
                child: VoiceMicBadge(size: badge, surface: gap),
              ),
            if (operating)
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: badge,
                  height: badge,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: style.fill,
                    border: Border.all(color: gap, width: 1.5),
                  ),
                  child: CustomPaint(
                    size: Size(glyphSize * 0.62, glyphSize),
                    painter: _ArrowGlyph(style.onFill),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Overlapping avatars of the people in a session, this viewer first, at most
/// [limit] of them and a "+N" for the rest. Whoever is operating is always
/// among those shown, on top, with the ring.
class ParticipantStack extends StatelessWidget {
  const ParticipantStack({
    super.key,
    required this.people,
    this.operatingId,
    this.size = 24,
    this.limit = 5,
    this.surface,
    this.selfId,
  });

  /// In the order they are shown.
  final List<CollaborationParticipant> people;
  final int? operatingId;
  final double size;
  final int limit;
  final Color? surface;

  /// This viewer, whose avatar has the second ring.
  final int? selfId;

  /// How many avatars are drawn and how many are left for the "+N".
  static (int shown, int hidden) split(int total, int limit) =>
      total <= limit ? (total, 0) : (limit, total - limit);

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final gap = surface ?? t.surfaceRaised;
    final (shown, hidden) = split(people.length, limit);
    final extent = ParticipantAvatar.extentOf(size);
    final step = size * 0.8;
    final chip = _MoreChip.widthOf(size);
    final width = hidden > 0 ? shown * step + chip : extent + (shown - 1) * step;
    final visible = people.take(shown).toList();
    // Painted from the back to the front: the first is in front of the second
    // and so on, but whoever talks is in front of those who do not, so that the
    // halo is not hidden, and whoever operates is in front of all.
    final paint = [
      for (var i = visible.length - 1; i >= 0; i--)
        if (visible[i].id != operatingId && !visible[i].talking) i,
      for (var i = visible.length - 1; i >= 0; i--)
        if (visible[i].id != operatingId && visible[i].talking) i,
      for (var i = 0; i < visible.length; i++)
        if (visible[i].id == operatingId) i,
    ];
    return SizedBox(
      width: width,
      height: extent,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (hidden > 0)
            Positioned(
              left: shown * step,
              top: 0,
              child: _MoreChip(count: hidden, size: size, surface: gap),
            ),
          for (final i in paint)
            Positioned(
              left: i * step,
              top: 0,
              child: _Separated(
                surface: gap,
                child: ParticipantAvatar(
                  key: ValueKey('participant-avatar-${visible[i].id}'),
                  person: visible[i],
                  size: size,
                  operating: visible[i].id == operatingId,
                  surface: gap,
                  isSelf: visible[i].id == selfId,
                  muteBadge: false,
                ),
              ),
            ),
          // The badges of the muted, over all the pictures. On the side that the
          // pile leaves free: the pictures before it cover the left of one, so
          // the badge sits at its right, except on the operator, whose right
          // corner has the arrow.
          for (final i in paint)
            if (visible[i].voiceMark == VoiceMark.muted)
              Positioned(
                left: visible[i].id == operatingId
                    ? i * step - 1
                    : i * step + extent - ParticipantAvatar.badgeOf(size) + 1,
                top: extent - ParticipantAvatar.badgeOf(size) + 1,
                child: VoiceMicBadge(
                  key: ValueKey('participant-badge-${visible[i].id}'),
                  size: ParticipantAvatar.badgeOf(size),
                  surface: gap,
                ),
              ),
        ],
      ),
    );
  }
}

/// Puts a ring of the background colour round an avatar, so that avatars that
/// overlap stay apart.
class _Separated extends StatelessWidget {
  const _Separated({required this.surface, required this.child});

  final Color surface;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(shape: BoxShape.circle, color: surface),
    child: child,
  );
}

/// "+3": how many more there are than avatars shown.
class _MoreChip extends StatelessWidget {
  const _MoreChip({required this.count, required this.size, required this.surface});

  final int count;
  final double size;
  final Color surface;

  /// Width of the chip with the ring of the background colour round it.
  static double widthOf(double size) => size * 1.45 + 2 * ParticipantAvatar.ring;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final extent = ParticipantAvatar.extentOf(size);
    return Container(
      width: widthOf(size),
      height: extent,
      alignment: Alignment.center,
      decoration: ShapeDecoration(shape: const StadiumBorder(), color: surface),
      child: Container(
        width: size * 1.45,
        height: size,
        alignment: Alignment.center,
        decoration: ShapeDecoration(shape: const StadiumBorder(), color: t.surfaceSunken),
        child: Text(
          '+$count',
          maxLines: 1,
          style: Theme.of(context).textTheme.labelSmall!.copyWith(
            fontSize: size * 0.46,
            fontWeight: FontWeight.w700,
            height: 1,
            color: t.textSecondary,
          ),
        ),
      ),
    );
  }
}
