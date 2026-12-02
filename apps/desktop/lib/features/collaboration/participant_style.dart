import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// The colour of a participant's marks on the whiteboard, as 0xRRGGBBAA. Marks
/// lie on the other computer's picture and look the same to everybody, so they do
/// not follow a viewer's light or dark theme: they use the light fills.
int participantInkRgba(int colorIndex) {
  final fill = ParticipantPalette.solid(colorIndex, Brightness.light);
  return ((fill.toARGB32() & 0xFFFFFF) << 8) | 0xFF;
}

/// Colours of one participant: [fill] for avatars, labels and pointers, and
/// [onFill] for what is written on it.
@immutable
class ParticipantStyle {
  const ParticipantStyle({required this.fill, required this.onFill});

  /// The colour of the participant with palette position [colorIndex] (counted
  /// from zero; larger numbers wrap round).
  factory ParticipantStyle.indexed(int colorIndex, {required bool dark}) {
    final fill = ParticipantPalette.solid(colorIndex, dark ? Brightness.dark : Brightness.light);
    return ParticipantStyle(fill: fill, onFill: ParticipantPalette.onColor(fill));
  }

  /// The colours of [person] under the theme in [context]. The person at the
  /// controlled computer is never given a palette colour: they are slate.
  factory ParticipantStyle.of(BuildContext context, CollaborationParticipant person) {
    final dark = context.kd.isDark;
    if (person.kind == CollaborationParticipantKind.local) {
      final fill = ParticipantPalette.local(dark ? Brightness.dark : Brightness.light);
      return ParticipantStyle(fill: fill, onFill: ParticipantPalette.onColor(fill));
    }
    return ParticipantStyle.indexed(person.colorIndex, dark: dark);
  }

  /// Number of colours in the palette.
  static int get paletteSize => ParticipantPalette.size;

  final Color fill;
  final Color onFill;

  /// A soft wash of the colour, for chips on a plain surface.
  Color wash(Color surface, [double strength = 0.16]) =>
      Color.alphaBlend(fill.withValues(alpha: strength), surface);

  /// Contrast ratio of two colours, from 1 to 21.
  static double contrast(Color a, Color b) => ParticipantPalette.contrast(a, b);
}

/// What a person is doing at the controlled computer, from the viewpoint of
/// the roster.
enum ParticipantRole {
  operating,
  locked,
  viewing,
  requesting,
  local,
  localOperating,
  agent,
  agentOperating,
}

/// Facts about a roster that the interface keeps asking.
extension CollaborationStateView on CollaborationState {
  /// The people who control the computer from elsewhere: remote and agent
  /// participants. The person at the computer is not counted.
  Iterable<CollaborationParticipant> get connected =>
      participants.where((p) => p.kind != CollaborationParticipantKind.local);

  int get connectedCount => connected.length;

  /// Several people are connected, so control has to be coordinated.
  bool get multi => supported && connectedCount >= 2;

  CollaborationParticipant? byId(int? id) {
    if (id == null) return null;
    for (final p in participants) {
      if (p.id == id) return p;
    }
    return null;
  }

  CollaborationParticipant? get self => byId(selfId);

  /// Whoever really holds the control right now, if anybody.
  CollaborationParticipant? get holder => byId(holderId);

  /// This viewer is the one whose input reaches the computer.
  bool get iHold => selfId != null && holderId == selfId && mode != CollaborationMode.local;

  /// The person at the computer is the one operating.
  bool get localOperating => mode == CollaborationMode.local || holderId == 0;

  bool get locked => mode == CollaborationMode.locked;

  /// This viewer has asked for control and has not been answered.
  bool get iRequested => selfId != null && requestingIds.contains(selfId);

  /// The roster in the order it is shown: this viewer first, then whoever is
  /// operating, then the rest in the order they came. The person at the
  /// computer is listed only while they are operating.
  List<CollaborationParticipant> get ordered {
    final me = self;
    final operator = holder;
    final first = [?me, if (operator != null && operator.id != me?.id) operator];
    final taken = {for (final p in first) p.id};
    return [
      ...first,
      for (final p in participants)
        if (!taken.contains(p.id) && p.kind != CollaborationParticipantKind.local) p,
    ];
  }

  /// The people counted in the title of the roster: connected ones only.
  List<CollaborationParticipant> get orderedConnected => [
    for (final p in ordered)
      if (p.kind != CollaborationParticipantKind.local) p,
  ];

  ParticipantRole roleOf(CollaborationParticipant p) {
    final operating = holderId == p.id;
    return switch (p.kind) {
      CollaborationParticipantKind.local =>
        operating ? ParticipantRole.localOperating : ParticipantRole.local,
      CollaborationParticipantKind.agent =>
        operating ? ParticipantRole.agentOperating : ParticipantRole.agent,
      CollaborationParticipantKind.remote =>
        operating
            ? (locked ? ParticipantRole.locked : ParticipantRole.operating)
            : requestingIds.contains(p.id)
            ? ParticipantRole.requesting
            : ParticipantRole.viewing,
    };
  }
}

/// The words for a role.
String participantRoleText(AppLocalizations l, ParticipantRole role) => switch (role) {
  ParticipantRole.operating => l.collabRoleOperating,
  ParticipantRole.locked => l.collabRoleLocked,
  ParticipantRole.viewing => l.collabRoleViewing,
  ParticipantRole.requesting => l.collabRoleRequesting,
  ParticipantRole.local => l.collabRoleLocal,
  ParticipantRole.localOperating => l.collabRoleLocalOperating,
  ParticipantRole.agent => l.collabRoleAgent,
  ParticipantRole.agentOperating => l.collabRoleAgentOperating,
};

/// The name to show for [p]: the person at the computer is "This computer".
String participantName(AppLocalizations l, CollaborationParticipant p) =>
    p.kind == CollaborationParticipantKind.local ? l.collabCursorOwnerLocal : p.displayName;

/// First letter of a name, as shown in an avatar.
String participantInitial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

/// Icon of the platform a participant connects from.
IconData collaborationPlatformIcon(CollaborationPlatform platform) => switch (platform) {
  CollaborationPlatform.windows => Icons.window_rounded,
  CollaborationPlatform.macos => Icons.laptop_mac_rounded,
  CollaborationPlatform.linux => Icons.terminal_rounded,
  CollaborationPlatform.android => Icons.phone_android_rounded,
  CollaborationPlatform.ios => Icons.phone_iphone_rounded,
  CollaborationPlatform.web => Icons.language_rounded,
  CollaborationPlatform.cli => Icons.terminal_rounded,
  CollaborationPlatform.unknown => Icons.devices_other_rounded,
};

/// Name of the platform a participant connects from.
String collaborationPlatformName(AppLocalizations l, CollaborationPlatform platform) =>
    switch (platform) {
      CollaborationPlatform.windows => l.platformWindows,
      CollaborationPlatform.macos => l.platformMacos,
      CollaborationPlatform.linux => l.platformLinux,
      CollaborationPlatform.android => l.platformAndroid,
      CollaborationPlatform.ios => l.platformIos,
      CollaborationPlatform.web => l.platformWeb,
      CollaborationPlatform.cli => l.collabPlatformCli,
      CollaborationPlatform.unknown => l.platformUnknown,
    };
