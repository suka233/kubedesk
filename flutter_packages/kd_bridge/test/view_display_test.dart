import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/src/native/native_second_screen.dart';

class _OffScreen extends Fake implements FlutterView {
  @override
  Display get display => throw TypeError();
}

class _OnScreen extends Fake implements FlutterView {
  _OnScreen(this.display);

  @override
  final Display display;
}

class _Display extends Fake implements Display {}

void main() {
  test('skips windows that are not on a display', () {
    final offScreen = _OffScreen();
    final shown = _OnScreen(_Display());
    final (view, display) = viewWithDisplay([offScreen, shown])!;
    expect(view, same(shown));
    expect(display, same(shown.display));
  });

  test('falls back to the first window without a display', () {
    final offScreen = _OffScreen();
    final (view, display) = viewWithDisplay([offScreen, _OffScreen()])!;
    expect(view, same(offScreen));
    expect(display, isNull);
    expect(viewWithDisplay(const []), isNull);
  });
}
