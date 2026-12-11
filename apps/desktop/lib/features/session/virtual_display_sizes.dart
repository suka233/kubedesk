import '../../l10n/l10n.dart';

/// The most pixels along one side that the other computer accepts for a
/// virtual display.
const int kVirtualMaxSide = 16383;

/// The most pixels in a whole virtual display that the other computer accepts.
const int kVirtualMaxPixels = 33554432;

/// The smallest side offered. The other computer takes anything from one pixel,
/// but nothing useful fits on a screen smaller than this.
const int kVirtualMinSide = 320;

/// What the other computer accepts for a virtual display.
bool virtualSizeFits(int width, int height) =>
    width >= 1 &&
    height >= 1 &&
    width <= kVirtualMaxSide &&
    height <= kVirtualMaxSide &&
    width * height <= kVirtualMaxPixels;

/// What is wrong with one side typed into the custom size dialog.
enum VirtualSideProblem { missing, tooSmall, tooLarge, odd }

/// Checks one side as typed. Sides are even like the sizes of the video the
/// other computer encodes, and like the sizes that matching the window uses.
VirtualSideProblem? checkVirtualSide(String text) {
  final value = int.tryParse(text.trim());
  if (value == null || value < 0) return VirtualSideProblem.missing;
  if (value < kVirtualMinSide) return VirtualSideProblem.tooSmall;
  if (value > kVirtualMaxSide) return VirtualSideProblem.tooLarge;
  if (value.isOdd) return VirtualSideProblem.odd;
  return null;
}

/// Where a preset is listed. [common] is shown in the menu itself, the others
/// each have a submenu of their own.
enum VirtualSizeGroup { common, laptop, small, portrait, tablet }

/// What a preset is for, as a few words after its size.
enum VirtualSizeTag {
  fullHd,
  qhd,
  uhd,
  laptopCompact,
  laptop,
  laptopSharp,
  laptopLarge,
  hd,
  hdPlus,
  laptopOld,
  portrait,
  portraitQhd,
  tablet,
  tabletLarge,
}

class VirtualSizePreset {
  const VirtualSizePreset(this.width, this.height, [this.tag]);

  final int width;
  final int height;
  final VirtualSizeTag? tag;
}

/// The sizes offered, by group, most common first. This screen's own size is
/// put in front of [VirtualSizeGroup.common] where it is known.
const Map<VirtualSizeGroup, List<VirtualSizePreset>> kVirtualSizePresets = {
  VirtualSizeGroup.common: [
    VirtualSizePreset(1920, 1080, VirtualSizeTag.fullHd),
    VirtualSizePreset(2560, 1440, VirtualSizeTag.qhd),
    VirtualSizePreset(3840, 2160, VirtualSizeTag.uhd),
  ],
  VirtualSizeGroup.laptop: [
    VirtualSizePreset(1440, 900, VirtualSizeTag.laptopCompact),
    VirtualSizePreset(1680, 1050, VirtualSizeTag.laptop),
    VirtualSizePreset(2560, 1600, VirtualSizeTag.laptopSharp),
    VirtualSizePreset(2880, 1800, VirtualSizeTag.laptopLarge),
  ],
  VirtualSizeGroup.small: [
    VirtualSizePreset(1280, 720, VirtualSizeTag.hd),
    VirtualSizePreset(1366, 768, VirtualSizeTag.laptopOld),
    VirtualSizePreset(1600, 900, VirtualSizeTag.hdPlus),
  ],
  VirtualSizeGroup.portrait: [
    VirtualSizePreset(1080, 1920, VirtualSizeTag.portrait),
    VirtualSizePreset(1440, 2560, VirtualSizeTag.portraitQhd),
  ],
  VirtualSizeGroup.tablet: [
    VirtualSizePreset(2048, 1536, VirtualSizeTag.tablet),
    VirtualSizePreset(2732, 2048, VirtualSizeTag.tabletLarge),
  ],
};

/// Shapes people know sizes by, as width : height.
const List<(int, int)> _knownRatios = [
  (16, 9),
  (16, 10),
  (4, 3),
  (3, 2),
  (5, 4),
  (21, 9),
  (32, 9),
  (1, 1),
];

/// The name of the shape of a screen, such as `16:9` or `9:16`; null when it
/// is none of the usual ones.
String? aspectRatioLabel(int width, int height) {
  if (width <= 0 || height <= 0) return null;
  final ratio = width / height;
  for (final (w, h) in _knownRatios) {
    if ((ratio / (w / h) - 1).abs() < 0.01) return '$w:$h';
    if ((ratio / (h / w) - 1).abs() < 0.01) return '$h:$w';
  }
  return null;
}

/// A few words on what a preset is for.
String virtualSizeTagText(AppLocalizations l, VirtualSizeTag tag) => switch (tag) {
  VirtualSizeTag.fullHd => l.sessionVirtualTagFullHd,
  VirtualSizeTag.qhd => l.sessionVirtualTagQhd,
  VirtualSizeTag.uhd => l.sessionVirtualTagUhd,
  VirtualSizeTag.laptopCompact => l.sessionVirtualTagLaptopCompact,
  VirtualSizeTag.laptop => l.sessionVirtualTagLaptop,
  VirtualSizeTag.laptopSharp => l.sessionVirtualTagLaptopSharp,
  VirtualSizeTag.laptopLarge => l.sessionVirtualTagLaptopLarge,
  VirtualSizeTag.hd => l.sessionVirtualTagHd,
  VirtualSizeTag.hdPlus => l.sessionVirtualTagHdPlus,
  VirtualSizeTag.laptopOld => l.sessionVirtualTagLaptopOld,
  VirtualSizeTag.portrait => l.sessionVirtualTagPortrait,
  VirtualSizeTag.portraitQhd => l.sessionVirtualTagPortraitQhd,
  VirtualSizeTag.tablet => l.sessionVirtualTagTablet,
  VirtualSizeTag.tabletLarge => l.sessionVirtualTagTabletLarge,
};

/// What the menu says after a size: what it is for, and its shape.
String? virtualSizeHint(AppLocalizations l, int width, int height, [VirtualSizeTag? tag]) {
  final parts = [
    ?(tag == null ? null : virtualSizeTagText(l, tag)),
    ?aspectRatioLabel(width, height),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Name of a group of presets in the menu.
String virtualSizeGroupText(AppLocalizations l, VirtualSizeGroup group) => switch (group) {
  VirtualSizeGroup.common => l.sessionVirtualGroupCommon,
  VirtualSizeGroup.laptop => l.sessionVirtualGroupLaptop,
  VirtualSizeGroup.small => l.sessionVirtualGroupSmall,
  VirtualSizeGroup.portrait => l.sessionVirtualGroupPortrait,
  VirtualSizeGroup.tablet => l.sessionVirtualGroupTablet,
};
