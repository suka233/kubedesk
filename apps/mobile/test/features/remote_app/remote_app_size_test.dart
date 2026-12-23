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
      final size = remoteAppSize(area, controls: 64);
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

  test('turning the phone and putting the toolbar away stay below the largest size', () {
    final upright = remoteAppSize(const Size(412, 700), controls: 64);
    final turned = remoteAppSize(const Size(764, 348), controls: 64);
    final bare = remoteAppSize(const Size(412, 764));
    for (final other in [turned, bare]) {
      expect(other.width, lessThanOrEqualTo(upright.maxWidth));
      expect(other.height, lessThanOrEqualTo(upright.maxHeight));
    }
    expect(upright.width, lessThanOrEqualTo(turned.maxWidth));
    expect(upright.height, lessThanOrEqualTo(turned.maxHeight));
  });

  test('the largest size is never so large that the screen loses its two pixels per point', () {
    for (final area in const [Size(320, 760), Size(393, 695), Size(900, 300)]) {
      final size = remoteAppSize(area, controls: 64);
      expect(size.maxWidth / size.width, lessThanOrEqualTo(2.375));
      expect(size.maxHeight / size.height, lessThanOrEqualTo(2.375));
    }
  });
}
