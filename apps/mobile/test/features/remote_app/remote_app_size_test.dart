import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_app_size.dart';

void main() {
  test('the screen has the shape of the picture and enough points for an application', () {
    for (final area in const [
      Size(393, 695),
      Size(734, 308),
      Size(320, 540),
      Size(412, 850),
      Size(700, 720),
      Size(1024, 1300),
    ]) {
      final size = remoteAppSize(area);
      expect(size.hiDpi, isTrue);
      expect(size.width.isEven && size.height.isEven, isTrue);
      expect(size.width / size.height, closeTo(area.width / area.height, 0.005), reason: '$area');
      final points = Size(size.width / 2, size.height / 2);
      expect(points.shortestSide, greaterThanOrEqualTo(540));
      expect(points.longestSide, greaterThanOrEqualTo(960));
    }
  });

  test('a phone gets the smallest screen that fits an application, a tablet its own size', () {
    final phone = remoteAppSize(const Size(393, 695));
    expect((phone.width, phone.height), (1086, 1920));
    final tablet = remoteAppSize(const Size(1024, 1300));
    expect((tablet.width, tablet.height), (2048, 2600));
  });

  // The other computer keeps the largest size of the first request.
  for (final page in const [
    Size(360, 800),
    Size(390, 844),
    Size(412, 915),
    Size(430, 932),
    Size(800, 1280),
    Size(1024, 1366),
  ]) {
    test('a page of ${page.width.toInt()} x ${page.height.toInt()} never needs another screen', () {
      final first = remoteAppSize(Size(page.width, page.height - 64));
      for (final (what, area) in [
        ('toolbar put away', page),
        ('turned', Size(page.height, page.width - 64)),
        ('turned, toolbar put away', page.flipped),
      ]) {
        final size = remoteAppSize(area);
        // A window wider than the screen makes the other computer enlarge it in its shape.
        final wide = math.max(1, 1000 * 2 / size.width);
        expect(size.width * wide, lessThanOrEqualTo(first.maxWidth), reason: what);
        expect(size.height * wide, lessThanOrEqualTo(first.maxHeight), reason: what);
      }
    });
  }

  test('no side is larger than what is known to work, whatever the shape', () {
    for (final area in const [Size(150, 1000), Size(1000, 150), Size(3000, 2000)]) {
      final size = remoteAppSize(area);
      expect(size.width, lessThanOrEqualTo(size.maxWidth));
      expect(size.height, lessThanOrEqualTo(size.maxHeight));
      expect(math.max(size.maxWidth, size.maxHeight), lessThanOrEqualTo(4664));
    }
  });
}
