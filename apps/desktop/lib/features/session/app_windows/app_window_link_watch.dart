import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../session_status.dart' show kPoorRttMs;

/// How the connection of a remote app's window is, for the island at its top.
enum AppIslandLink {
  good,

  /// Slow to answer, or nothing has arrived for a few seconds.
  poor,

  /// The connection was lost and is being restored.
  reconnecting,

  /// The session is over.
  lost,
}

/// A connection called poor is called good again only below this round trip.
const int kAppWindowGoodRttMs = 120;

/// How many samples in a row it takes to call the connection poor, and to take that back.
/// They come twice a second.
const int kAppWindowPoorSamples = 6;
const int kAppWindowGoodSamples = 10;

/// Judges the connection from what the session reports, without going back and forth where
/// the delay is about at the limit.
class AppWindowLinkWatch extends ChangeNotifier {
  AppWindowLinkWatch({required this._state, required this._stats, this._link}) {
    _state.addListener(_update);
    _stats.addListener(_sampled);
    _link?.addListener(_update);
    _value = _judge();
  }

  final ValueListenable<SessionState> _state;
  final ValueListenable<SessionStats> _stats;
  final ValueListenable<LinkStatus>? _link;
  late AppIslandLink _value;
  bool _slow = false;
  int _against = 0;

  AppIslandLink get value => _value;

  /// Counts the samples in a row that speak against what the connection is called now.
  void _sampled() {
    final rtt = _stats.value.rttMs;
    final against = _slow ? rtt < kAppWindowGoodRttMs : rtt >= kPoorRttMs;
    _against = against ? _against + 1 : 0;
    if (_against < (_slow ? kAppWindowGoodSamples : kAppWindowPoorSamples)) return;
    _slow = !_slow;
    _against = 0;
    _update();
  }

  void _update() {
    final next = _judge();
    if (next == _value) return;
    _value = next;
    notifyListeners();
  }

  AppIslandLink _judge() {
    final state = _state.value;
    if (state.isClosed) return AppIslandLink.lost;
    if (state.kind != SessionStateKind.connected) return AppIslandLink.reconnecting;
    return switch (_link?.value.health) {
      LinkHealth.reconnecting => AppIslandLink.reconnecting,
      LinkHealth.stalled => AppIslandLink.poor,
      LinkHealth.good || null => _slow ? AppIslandLink.poor : AppIslandLink.good,
    };
  }

  @override
  void dispose() {
    _state.removeListener(_update);
    _stats.removeListener(_sampled);
    _link?.removeListener(_update);
    super.dispose();
  }
}
