import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collab_labels.dart';
import 'collab_paint.dart';
import 'collab_palette.dart';
import 'voice_marks.dart';

/// A coloured circle with the first letter of a name.
///
/// The one who operates has a ring in their colour around the circle and a small
/// pointer on its corner. The box is the same size with or without the ring, so
/// that nothing around it moves when the operator changes.
///
/// With [showVoice], whoever talks in a voice call has a soft halo round the circle
/// (see [SpeakingHalo]), and whoever is in the call with the microphone off has a
/// struck-through microphone on the lower left corner. Neither takes any room.
class ParticipantAvatar extends StatelessWidget {
  const ParticipantAvatar({
    super.key,
    required this.participant,
    this.size = 28,
    this.operating = false,
    this.locked = false,
    this.gap,
    this.bare = false,
    this.showVoice = false,
    this.overlapped = false,
  });

  final CollaborationParticipant participant;

  /// The avatar lies partly under the one before it, which would hide a badge on its left: the
  /// muted microphone goes to the lower right corner then (to the left if the corner is taken by
  /// the pointer of whoever operates).
  final bool overlapped;

  /// Draw the marks of a voice call: the halo of talking, the muted microphone.
  final bool showVoice;

  /// Diameter of the coloured circle.
  final double size;

  /// Only the circle: no ring and no edge, so the box is as big as the circle. For an avatar
  /// that stands alone, like the one beside a chat message.
  final bool bare;

  /// The participant holds control.
  final bool operating;

  /// Control is locked to them: the pointer on the corner is a lock.
  final bool locked;

  /// The colour of what the avatar lies on; its edge, so that avatars that overlap
  /// stay apart. The raised surface of the theme when null.
  final Color? gap;

  /// Width of the ring and of the gap between ring and circle.
  static const double ring = 2;
  static const double ringGap = 1.5;

  /// Edge length of the box of an avatar of [size].
  static double boxOf(double size) => size + 2 * (ring + ringGap);

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final look = ParticipantLook.of(participant, t.brightness);
    final l = context.l10n;
    final name = participantName(l, participant);
    final surface = gap ?? t.surfaceRaised;
    final box = bare ? size : boxOf(size);
    final badge = (size * 0.46).clamp(11.0, 18.0);
    final voice = showVoice && !bare;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: box,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // The ring of whoever operates, in their colour at the outer edge.
            if (operating && !bare)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: look.fill, width: ring),
                  ),
                ),
              ),
            // The colour of what the avatar lies on, a little wider than the avatar:
            // avatars that overlap stay apart.
            if (!bare)
              Center(
                child: Container(
                  width: size + 2 * ringGap,
                  height: size + 2 * ringGap,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: surface),
                ),
              ),
            // The halo of talking: outside the ring of an operator, hugging the circle
            // otherwise.
            if (voice && participant.talking)
              Positioned.fill(
                child: Center(
                  child: SpeakingHalo(color: look.fill, diameter: operating ? box : size),
                ),
              ),
            Center(
              child: Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: look.fill),
                child: participant.kind == CollaborationParticipantKind.local
                    ? Icon(Icons.desktop_windows_rounded, size: size * 0.5, color: look.on)
                    : Text(
                        participantInitial(name),
                        style: TextStyle(
                          color: look.on,
                          fontSize: size * 0.43,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
              ),
            ),
            if (voice && participant.voiceMark == VoiceMark.muted)
              Positioned(
                left: overlapped && !operating ? null : -badge * 0.18,
                right: overlapped && !operating ? -badge * 0.18 : null,
                bottom: -badge * 0.18,
                child: VoiceMicBadge(size: badge, surface: surface),
              ),
            if (operating && !bare)
              Positioned(
                right: -badge * 0.18,
                bottom: -badge * 0.18,
                child: Container(
                  width: badge,
                  height: badge,
                  decoration: BoxDecoration(
                    color: surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: look.fill, width: 1.5),
                  ),
                  alignment: Alignment.center,
                  child: locked
                      ? Icon(Icons.lock_rounded, size: badge * 0.62, color: look.fill)
                      : Padding(
                          padding: EdgeInsets.only(left: badge * 0.04),
                          child: PointerGlyph(color: look.fill, size: badge * 0.72),
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The avatars of the roster, overlapping: at most [limit], then a "+N".
class AvatarStack extends StatelessWidget {
  const AvatarStack({
    super.key,
    required this.people,
    this.holderId,
    this.locked = false,
    this.size = 28,
    this.limit = 5,
    this.gap,
    this.showVoice = false,
  });

  /// In the order they are shown: this phone first.
  final List<CollaborationParticipant> people;

  /// Draw the marks of a voice call on each avatar. Whoever talks is painted in front of
  /// those who do not, so that the halo is not hidden; whoever operates is in front of all.
  final bool showVoice;
  final int? holderId;
  final bool locked;
  final double size;
  final int limit;
  final Color? gap;

  /// Each avatar covers the one behind it by about a fifth of its width.
  static double _stepOf(double size) => size * 0.78;

  /// The width a stack of [count] people takes.
  static double widthOf(int count, {double size = 28, int limit = 5}) {
    final shown = math.min(count, limit);
    final step = _stepOf(size);
    return count > limit
        ? step * shown + 1 + size + 4
        : ParticipantAvatar.boxOf(size) + step * (shown - 1);
  }

  /// The indices of [shown] from the back to the front. The first avatar lies on top of the
  /// second and so on, but with voice marks whoever talks is in front of those who do not,
  /// and whoever operates is in front of all.
  List<int> _paintOrder(List<CollaborationParticipant> shown) {
    final back = [for (var i = shown.length - 1; i >= 0; i--) i];
    if (!showVoice) return back;
    bool operates(int i) => shown[i].id == holderId;
    bool talks(int i) => shown[i].talking;
    return [
      for (final i in back)
        if (!operates(i) && !talks(i)) i,
      for (final i in back)
        if (!operates(i) && talks(i)) i,
      for (final i in back)
        if (operates(i)) i,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final shown = people.length > limit ? people.take(limit).toList() : people;
    final more = people.length - shown.length;
    final box = ParticipantAvatar.boxOf(size);
    final step = _stepOf(size);
    return SizedBox(
      width: widthOf(people.length, size: size, limit: limit),
      height: box,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Painted from the back: the first avatar lies on top of the second.
          for (final i in _paintOrder(shown))
            Positioned(
              key: ValueKey('collab-avatar-${shown[i].id}'),
              left: step * i,
              child: ParticipantAvatar(
                participant: shown[i],
                size: size,
                operating: shown[i].id == holderId,
                locked: locked && shown[i].id == holderId,
                gap: gap,
                showVoice: showVoice,
                overlapped: true,
              ),
            ),
          if (more > 0)
            Positioned(
              left: step * shown.length + 1,
              top: (box - size) / 2,
              child: Container(
                width: size + 4,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(size / 2),
                  border: Border.all(color: t.outlineStrong),
                ),
                child: Text(
                  context.l10n.collabStackMore(more),
                  style: Theme.of(context).textTheme.labelSmall!.copyWith(
                    color: t.textSecondary,
                    fontSize: size * 0.4,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
