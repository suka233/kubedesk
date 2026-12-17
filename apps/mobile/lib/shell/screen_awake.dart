import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the screen from turning off while somebody looks at something that nobody touches: a
/// cast that is received, a second screen. Every page that needs it holds it and lets it go when
/// it goes away; the screen may turn off again when nobody holds it.
///
/// The platform side is the channel [channelName] with the method `set` and the argument `on`.
/// Where the channel is not there the screen simply keeps its normal timeout.
abstract final class ScreenAwake {
  static const String channelName = 'kubedesk/screen_awake';
  static const MethodChannel _channel = MethodChannel(channelName);
  static int _holders = 0;

  /// How many pages hold the screen awake now.
  @visibleForTesting
  static int get holders => _holders;

  /// Starts to hold the screen awake; pair it with [release].
  static Future<void> hold() async {
    if (_holders++ == 0) await _set(true);
  }

  /// Lets go of one hold. The screen may turn off again when the last one is gone.
  static Future<void> release() async {
    if (_holders > 0 && --_holders == 0) await _set(false);
  }

  static Future<void> _set(bool on) async {
    try {
      await _channel.invokeMethod<void>('set', <String, Object>{'on': on});
    } on MissingPluginException {
      // No platform side: nothing to keep awake.
    } on PlatformException {
      // The platform refused; the screen keeps its timeout.
    }
  }
}
