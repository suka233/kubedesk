import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';

void main() {
  const remote = Size(1920, 1080);

  group('fit', () {
    test('keeps the aspect ratio and centres the picture', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(1000, 600),
        mode: VideoScaleMode.fit,
      );
      expect(l.picture.width, closeTo(1000, 0.001));
      expect(l.picture.height, closeTo(562.5, 0.001));
      expect(l.picture.left, closeTo(0, 1e-9));
      expect(l.picture.top, closeTo(18.75, 0.001));
      expect(l.scaleX, closeTo(l.scaleY, 1e-9));
    });

    test(
      'letterboxes top and bottom in a tall viewport and left and right in a wide one',
      () {
        final tall = VideoLayout.compute(
          remote: remote,
          viewport: const Size(800, 800),
          mode: VideoScaleMode.fit,
        );
        expect(tall.picture.width, 800);
        expect(tall.picture.top, greaterThan(0));
        final wide = VideoLayout.compute(
          remote: remote,
          viewport: const Size(2400, 600),
          mode: VideoScaleMode.fit,
        );
        expect(wide.picture.height, closeTo(600, 0.001));
        expect(wide.picture.left, greaterThan(0));
      },
    );

    test('maps the picture centre and corners to remote pixels', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(1000, 600),
        mode: VideoScaleMode.fit,
      );
      expect(
        l.toRemote(const Offset(500, 300)),
        offsetCloseTo(const Offset(960, 540)),
      );
      expect(l.toRemote(l.picture.topLeft), offsetCloseTo(Offset.zero));
      expect(
        l.toRemote(l.picture.bottomRight),
        offsetCloseTo(const Offset(1919, 1079)),
      );
    });

    test('clamps points in the letterbox to the display', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(1000, 600),
        mode: VideoScaleMode.fit,
      );
      expect(l.hits(const Offset(500, 5)), isFalse);
      expect(l.toRemote(const Offset(500, 5)).dy, 0);
      expect(l.toRemote(const Offset(-50, 300)).dx, 0);
      expect(
        l.toRemote(const Offset(2000, 700)),
        offsetCloseTo(const Offset(1919, 1079)),
      );
    });

    test('round-trips through toCanvas', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(731, 413),
        mode: VideoScaleMode.fit,
      );
      const p = Offset(1234, 567);
      expect(l.toRemote(l.toCanvas(p)), offsetCloseTo(p));
    });
  });

  group('stretch', () {
    test('fills the viewport with independent scales', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(960, 1080),
        mode: VideoScaleMode.stretch,
      );
      expect(l.picture, const Rect.fromLTWH(0, 0, 960, 1080));
      expect(l.scaleX, 0.5);
      expect(l.scaleY, 1);
      expect(
        l.toRemote(const Offset(480, 540)),
        offsetCloseTo(const Offset(960, 540)),
      );
    });
  });

  group('original', () {
    test('is centred when smaller than the viewport', () {
      final l = VideoLayout.compute(
        remote: const Size(800, 600),
        viewport: const Size(1000, 800),
        mode: VideoScaleMode.original,
      );
      expect(l.canvas, const Size(1000, 800));
      expect(l.picture, const Rect.fromLTWH(100, 100, 800, 600));
      expect(l.scaleX, 1);
      expect(l.toRemote(const Offset(100, 100)), Offset.zero);
    });

    test('grows the canvas to the picture when larger and keeps 1:1', () {
      final l = VideoLayout.compute(
        remote: remote,
        viewport: const Size(1000, 600),
        mode: VideoScaleMode.original,
      );
      expect(l.canvas, remote);
      expect(l.picture, Offset.zero & remote);
      expect(l.scaleX, 1);
      // The caller adds the scroll offset before mapping.
      const scroll = Offset(300, 200);
      expect(l.toRemote(const Offset(10, 20) + scroll), const Offset(310, 220));
    });

    test('mixed: wider than the viewport, shorter than it', () {
      final l = VideoLayout.compute(
        remote: const Size(1500, 400),
        viewport: const Size(1000, 600),
        mode: VideoScaleMode.original,
      );
      expect(l.canvas, const Size(1500, 600));
      expect(l.picture, const Rect.fromLTWH(0, 100, 1500, 400));
    });
  });

  test('empty sizes give an empty picture instead of NaN', () {
    final l = VideoLayout.compute(
      remote: Size.zero,
      viewport: const Size(100, 100),
      mode: VideoScaleMode.fit,
    );
    expect(l.picture.isEmpty, isTrue);
    expect(l.toRemote(const Offset(10, 10)), Offset.zero);
  });
}

Matcher offsetCloseTo(Offset expected, [double tolerance = 1e-6]) =>
    _OffsetMatcher(expected, tolerance);

class _OffsetMatcher extends Matcher {
  const _OffsetMatcher(this.expected, this.tolerance);
  final Offset expected;
  final double tolerance;

  @override
  bool matches(Object? item, Map<dynamic, dynamic> matchState) =>
      item is Offset && (item - expected).distance <= tolerance;

  @override
  Description describe(Description description) =>
      description.add('within $tolerance of $expected');
}
