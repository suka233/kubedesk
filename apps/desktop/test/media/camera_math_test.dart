import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'camera_math.dart';

void main() {
  test('zoom is logarithmic and crop edges move around a fixed point', () {
    const start = CameraPose(math.Point(560, 350), 1);
    const end = CameraPose(math.Point(840, 175), 4);
    final halfway = start.interpolate(end, 0.5);
    expect(halfway.zoom, 2);
    expect(halfway.center.x, closeTo(746.6666666667, 1e-9));
    expect(halfway.center.y, closeTo(233.3333333333, 1e-9));
    expect(start.interpolate(end, 0), same(start));
    expect(start.interpolate(end, 1), same(end));

    // This scene point projects to the same output point throughout the zoom.
    const pivot = math.Point(2800 / 3, 350 / 3);
    for (final t in [0.0, 0.2, 0.5, 0.8, 1.0]) {
      final crop = start.interpolate(end, t).crop(1120, 700);
      expect((pivot.x - crop.left) / crop.width, closeTo(5 / 6, 1e-9));
      expect((pivot.y - crop.top) / crop.height, closeTo(1 / 6, 1e-9));
      final reverse = end.interpolate(start, 1 - t).crop(1120, 700);
      expect(reverse.left, closeTo(crop.left, 1e-9));
      expect(reverse.top, closeTo(crop.top, 1e-9));
    }
  });

  test('a pan is linear, including the limit of nearly equal zooms', () {
    const from = CameraPose(math.Point(200, 200), 2);
    const to = CameraPose(math.Point(400, 300), 2);
    expect(from.interpolate(to, 0.25).center, const math.Point(250, 225));
    const near = CameraPose(math.Point(400, 300), 2.00000000001);
    expect(from.interpolate(near, 0.25).center.x, closeTo(250, 1e-8));
  });

  test('crops stay inside all edges through a pan, zoom and reset', () {
    const width = 1120.0;
    const height = 700.0;
    const wide = CameraPose(math.Point(560, 350), 1);
    final topRight = const CameraPose(math.Point(1200, -200), 3).clampedTo(width, height);
    final bottomLeft = const CameraPose(math.Point(-200, 900), 3).clampedTo(width, height);
    expect(topRight.crop(width, height).right, closeTo(width, 1e-9));
    expect(topRight.crop(width, height).top, 0);
    expect(bottomLeft.crop(width, height).bottom, closeTo(height, 1e-9));
    expect(bottomLeft.crop(width, height).left, 0);
    for (final (from, to) in [(wide, topRight), (topRight, bottomLeft), (bottomLeft, wide)]) {
      for (var step = 0; step <= 100; step++) {
        final crop = from.interpolate(to, cameraEaseInOutCubic(step / 100)).crop(width, height);
        expect(crop.left, greaterThanOrEqualTo(0));
        expect(crop.top, greaterThanOrEqualTo(0));
        expect(crop.right, lessThanOrEqualTo(width));
        expect(crop.bottom, lessThanOrEqualTo(height));
        expect(crop.width / crop.height, closeTo(width / height, 1e-12));
      }
    }
    expect(wide.crop(width, height), const math.Rectangle(0, 0, width, height));
  });

  test('easeInOutCubic follows the cubic and reaches both endpoints', () {
    expect(cameraEaseInOutCubic(0), 0);
    expect(cameraEaseInOutCubic(1), 1);
    // The Bézier at parameter 1/4 has these x and y coordinates.
    expect(cameraEaseInOutCubic(0.33765625), closeTo(0.175234375, 1e-9));
    expect(cameraEaseInOutCubic(0.5), closeTo(0.516875, 1e-9));
    var previous = 0.0;
    for (var step = 1; step <= 100; step++) {
      final next = cameraEaseInOutCubic(step / 100);
      expect(next, greaterThan(previous));
      previous = next;
    }
  });
}
