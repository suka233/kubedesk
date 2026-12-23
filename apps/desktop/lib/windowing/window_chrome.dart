import 'package:flutter/widgets.dart';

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

/// Height of a title bar without tabs on Windows, as the system's own.
const double kCaptionHeight = 32;

/// Where the note that somebody controls this computer sits: in the title bar
/// or the tab strip, under the tabs of a vertical strip, or over the content
/// where there is neither.
enum ControlNotePlace { titleBar, sidebar, floating }

/// Builds that note; it takes no room while nobody controls this computer.
typedef ControlNoteBuilder = Widget Function(BuildContext context, ControlNotePlace place);

/// Geometry of the window decoration the tab strip has to fit around.
///
/// On macOS the strip is drawn inside a transparent native title bar, so it
/// starts after the traffic-light buttons and doubles as the window drag
/// area. On Windows it takes the place of the native caption and ends with the
/// window buttons. On Linux the native caption stays and the strip sits below it.
@immutable
class WindowChrome {
  const WindowChrome({required this.capabilities, this.fullscreen = false});

  final WindowCapabilities capabilities;
  final bool fullscreen;

  /// True when the strip is part of the title bar and must provide dragging.
  bool get integrated => capabilities.integratedChrome;

  /// True when the interface draws the window buttons (Windows).
  bool get drawsButtons => capabilities.isWindows && !fullscreen;

  /// Height of the horizontal strip (and of the drag band above a vertical one).
  double get stripHeight => capabilities.chromeHeight;

  /// Height of a title bar without tabs.
  double get titleHeight => capabilities.isWindows ? kCaptionHeight : stripHeight;

  /// Space the strip leaves free at its leading edge for native buttons.
  double get leadingInset => integrated && !fullscreen ? capabilities.leadingInset : 0;

  /// Height reserved above a vertical strip's tabs for the native buttons.
  double get verticalTopInset => capabilities.isMac && !fullscreen ? stripHeight : 8;
}
