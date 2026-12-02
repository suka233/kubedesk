import 'package:flutter/foundation.dart';

import 'window_host.dart';

/// Width of the band along the edge of a window in full screen (the top, or
/// the left with a vertical strip) in which resting the pointer brings out
/// the tab strip.
const double kStripRevealEdge = 5;

/// How long the pointer rests in that band before the strip slides out, and
/// how long the strip stays once the pointer left it.
const Duration kStripRevealDwell = Duration(milliseconds: 300);
const Duration kStripHideDelay = Duration(milliseconds: 400);

/// The second Esc leaves full screen when it comes within this time of the
/// first one.
const Duration kExitFullscreenWindow = Duration(seconds: 1);

/// How long the note about leaving full screen stays after entering it.
const Duration kFullscreenHintTime = Duration(milliseconds: 3600);

/// Geometry of the window decoration the tab strip has to fit around.
///
/// On macOS the strip is drawn inside a transparent native title bar, so it
/// starts after the traffic-light buttons and doubles as the window drag
/// area. On Windows the native caption stays and the strip sits below it.
@immutable
class WindowChrome {
  const WindowChrome({required this.capabilities, this.fullscreen = false});

  final WindowCapabilities capabilities;
  final bool fullscreen;

  /// True when the strip is part of the title bar and must provide dragging.
  bool get integrated => capabilities.integratedChrome;

  /// Height of the horizontal strip (and of the drag band above a vertical one).
  double get stripHeight => capabilities.chromeHeight;

  /// Space the strip leaves free at its leading edge for native buttons.
  double get leadingInset => integrated && !fullscreen ? capabilities.leadingInset : 0;

  /// Height reserved above a vertical strip's tabs for the native buttons.
  double get verticalTopInset => integrated && !fullscreen ? stripHeight : 8;
}
