import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

/// How one participant looks: the fill of the avatar and name tags, and the
/// colour of the letters on it. The colours themselves are [ParticipantPalette]'s.
@immutable
class ParticipantLook {
  const ParticipantLook(this.fill, this.on);

  factory ParticipantLook.of(CollaborationParticipant p, Brightness brightness) {
    final fill = p.kind == CollaborationParticipantKind.local
        ? ParticipantPalette.local(brightness)
        : ParticipantPalette.solid(p.colorIndex, brightness);
    return ParticipantLook(fill, ParticipantPalette.onColor(fill));
  }

  final Color fill;
  final Color on;

  @override
  bool operator ==(Object other) =>
      other is ParticipantLook && other.fill == fill && other.on == on;

  @override
  int get hashCode => Object.hash(fill, on);
}
