import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The eight colours that tell the participants of a shared session apart. Red is
/// left out on purpose: it means an error everywhere else in the apps.
///
/// This is the one place the values are kept. The desktop and phone apps read them
/// from here; the web client keeps a copy of the same hex values in its own style
/// sheet and a test there compares it with this file.
///
/// The host hands every participant a colour index that stays the same for the
/// whole session; groups of more than eight reuse colours. The light set is a little
/// deeper so that a colour still stands out on a white sheet, the dark set a little
/// brighter for the same reason on a dark one. Every light fill carries white text
/// and every dark fill carries near-black text, at a contrast of at least 4.5.
abstract final class ParticipantPalette {
  /// Number of colours in each set.
  static const int size = 8;

  static const List<Color> light = [
    Color(0xFF2563EB), // blue
    Color(0xFFBA5209), // orange
    Color(0xFF16803C), // green
    Color(0xFF7C3AED), // violet
    Color(0xFF0E7C86), // teal
    Color(0xFFB02A9E), // magenta
    Color(0xFF9A6700), // ochre
    Color(0xFF5F7F0A), // olive
  ];

  static const List<Color> dark = [
    Color(0xFF6C9BFF), // blue
    Color(0xFFFF9B4A), // orange
    Color(0xFF4CC27F), // green
    Color(0xFFA98BFF), // violet
    Color(0xFF3CC4D2), // teal
    Color(0xFFE57BD4), // magenta
    Color(0xFFE0B73D), // ochre
    Color(0xFFA9CC4B), // olive
  ];

  /// The colour of the person at the controlled computer, who is not one of the
  /// participants: a neutral slate, so that it can never be taken for the first.
  static const Color localLight = Color(0xFF4B5565);
  static const Color localDark = Color(0xFFA3ACBA);

  static const Color _lightText = Color(0xFFFFFFFF);
  static const Color _darkText = Color(0xFF0E1117);

  /// The slot of a host-assigned colour index; larger and negative numbers wrap round.
  static int slot(int colorIndex) => ((colorIndex % size) + size) % size;

  /// The fill for the participant with [colorIndex] under [brightness].
  static Color solid(int colorIndex, Brightness brightness) =>
      (brightness == Brightness.dark ? dark : light)[slot(colorIndex)];

  /// The fill for the person at the controlled computer under [brightness].
  static Color local(Brightness brightness) =>
      brightness == Brightness.dark ? localDark : localLight;

  /// Whichever of white and near-black reads better on [background].
  static Color onColor(Color background) =>
      contrast(background, _lightText) >= contrast(background, _darkText) ? _lightText : _darkText;

  /// WCAG contrast ratio of two opaque colours, from 1 to 21.
  static double contrast(Color a, Color b) {
    final x = a.computeLuminance();
    final y = b.computeLuminance();
    return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
  }
}
