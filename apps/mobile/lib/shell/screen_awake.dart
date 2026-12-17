import 'package:flutter/foundation.dart';
import 'package:kd_texture/kd_texture.dart';

/// The one owner of how the window is presented while something is looked at that nobody
/// touches: a cast that is received, a second screen. It has two settings, and both go to the
/// platform together through [KdTexture.mobilePresentation], which keeps what the window had
/// before and puts it back when both are off:
///
/// * low-latency presentation of the picture, which the page that opens casts and second screens
///   switches ([setLowLatency]);
/// * keeping the screen from turning off, which every page that needs it holds ([hold]) and lets
///   go of when it goes away ([release]). The screen is also kept on while low-latency
///   presentation is.
///
/// Because they are one request, none of them can undo what another asked for: the screen turns
/// off again only when nobody holds it and nothing is presented.
abstract final class ScreenAwake {
  static int _holders = 0;
  static bool _lowLatency = false;

  /// What the platform was last told: low-latency and keep-awake; null while it was told nothing
  /// that is still to be put back.
  static (bool, bool)? _sent;

  /// How many pages hold the screen awake now.
  @visibleForTesting
  static int get holders => _holders;

  /// Whether low-latency presentation is on.
  @visibleForTesting
  static bool get lowLatency => _lowLatency;

  /// Starts to hold the screen awake; pair it with [release].
  static Future<void> hold() async {
    _holders++;
    await _apply(force: false);
  }

  /// Lets go of one hold. The screen may turn off again when the last one is gone.
  static Future<void> release() async {
    if (_holders == 0) return;
    _holders--;
    await _apply(force: false);
  }

  /// Turns low-latency presentation on or off. Returns the refresh rate the platform prefers for
  /// the display, when it said.
  static Future<double?> setLowLatency(bool on) {
    _lowLatency = on;
    return _apply(force: true);
  }

  /// Tells the platform what is wanted now. A change of the holders alone is not told again when
  /// it changes nothing; a change of the presentation always is, as the display may prefer
  /// another rate after a turn.
  static Future<double?> _apply({required bool force}) async {
    final keepAwake = _holders > 0 || _lowLatency;
    final wanted = (_lowLatency, keepAwake);
    final active = keepAwake || _lowLatency;
    // Nothing was asked for and nothing is to be put back.
    if (!active && _sent == null) return null;
    if (!force && _sent == wanted) return null;
    _sent = active ? wanted : null;
    try {
      return await KdTexture.mobilePresentation(lowLatency: _lowLatency, keepAwake: keepAwake);
    } on Object {
      // The platform refused, or there is none: the screen keeps its timeout.
      return null;
    }
  }

  /// Forgets what was asked (tests).
  @visibleForTesting
  static void reset() {
    _holders = 0;
    _lowLatency = false;
    _sent = null;
  }
}
