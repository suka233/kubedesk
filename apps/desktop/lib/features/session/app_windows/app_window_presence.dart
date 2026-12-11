/// How much of a window of a remote app the person has in front of them. The other
/// computer sends the picture of the window at a rate that goes with it.
enum AppWindowPresence {
  /// The window has the keyboard: the full rate.
  foreground,

  /// The window is on the screen, but another window has the keyboard: a lower rate.
  background,

  /// The window is minimized, or covered all over: about one picture a second.
  hidden,
}
