import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

/// Counts the frames a screen draws while nothing touches it, and how much of
/// the screen each of them redraws.
///
/// Time is the tester's fake time, moved on one display refresh at a time. A
/// refresh draws a frame only when something asked for one (an animation that
/// runs, a timer that changed what is shown), which is what the real engine
/// does too, so the number is the one a 60 Hz screen would see.
class FrameMeter {
  FrameMeter(this.tester) {
    tester.binding.addPersistentFrameCallback(_onFrame);
    final origin = SecondClock.currentTime();
    SecondClock.source = () => origin.add(elapsed);
    addTearDown(() => SecondClock.source = DateTime.now);
  }

  final WidgetTester tester;

  /// One refresh of a 60 Hz screen.
  static const Duration refresh = Duration(microseconds: 16667);

  /// Fake time that went by while measuring; the shared one-second clock reads it.
  Duration elapsed = Duration.zero;

  bool _counting = false;
  int _painting = 0;

  /// How many render objects each frame of the last span painted: a measure of
  /// how much of the screen the frame redrew.
  final List<int> paintsPerFrame = [];

  /// The frames drawn in the last span.
  int get frames => paintsPerFrame.length;

  /// The render objects painted by the frame in the middle of the last span's
  /// frames, when ordered by that number: what a typical frame redraws, without
  /// the one in a second that redraws more.
  int get typicalPaints {
    if (paintsPerFrame.isEmpty) return 0;
    final sorted = [...paintsPerFrame]..sort();
    return sorted[sorted.length ~/ 2];
  }

  /// The most any frame of the last span painted.
  int get mostPaints => paintsPerFrame.fold(0, math.max);

  void _onFrame(Duration timeStamp) {
    if (_counting) paintsPerFrame.add(_painting);
    _painting = 0;
  }

  /// Lets [span] go by and returns the number of frames drawn in it.
  Future<int> framesIn(Duration span) async {
    paintsPerFrame.clear();
    _painting = 0;
    _counting = true;
    debugOnProfilePaint = (_) => _painting++;
    try {
      for (var spent = Duration.zero; spent < span; spent += refresh) {
        elapsed += refresh;
        await tester.pump(refresh);
      }
    } finally {
      _counting = false;
      debugOnProfilePaint = null;
    }
    return frames;
  }
}
