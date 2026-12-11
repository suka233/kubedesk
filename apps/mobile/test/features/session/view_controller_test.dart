import 'dart:ui';

import 'package:flutter/painting.dart' show EdgeInsets;

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

RemoteViewController make({
  Size viewport = const Size(400, 400),
  Size remote = const Size(800, 800),
}) => RemoteViewController()..configure(viewport: viewport, remote: remote);

void main() {
  test('the picture is fitted and centred by default', () {
    final v = make(viewport: const Size(400, 800), remote: const Size(1600, 800));
    expect(v.fitScale, 0.25);
    expect(v.picture, const Rect.fromLTWH(0, 300, 400, 200));
    expect(v.isZoomed, isFalse);
  });

  test('view and remote positions convert both ways and clamp', () {
    final v = make();
    expect(v.toRemote(const Offset(100, 200)), const Offset(200, 400));
    expect(v.toView(const Offset(200, 400)), const Offset(100, 200));
    expect(v.toRemote(const Offset(-50, 900)), const Offset(0, 799));
    final letterbox = make(viewport: const Size(400, 800));
    expect(letterbox.hits(const Offset(100, 50)), isFalse);
    expect(letterbox.hits(const Offset(100, 400)), isTrue);
  });

  test('zoom keeps the point under the fingers and stays within limits', () {
    final v = make();
    final before = v.toRemote(const Offset(100, 300));
    v.zoomBy(2, const Offset(100, 300));
    expect(v.zoom, 2);
    final after = v.toView(before);
    expect(after.dx, closeTo(100, 0.001));
    expect(after.dy, closeTo(300, 0.001));
    v.zoomBy(100, const Offset(100, 300));
    expect(v.zoom, v.maxZoom);
    expect(v.scale, closeTo(RemoteViewController.maxScale, 0.001));
    v.zoomBy(0.0001, const Offset(100, 300));
    expect(v.zoom, 1);
    expect(v.pan, Offset.zero);
  });

  test('the zoomed picture cannot be pushed away from the viewport edges', () {
    final v = make()..zoomBy(2, const Offset(200, 200));
    v.panBy(const Offset(5000, 5000));
    expect(v.picture.left, closeTo(0, 0.001));
    expect(v.picture.top, closeTo(0, 0.001));
    v.panBy(const Offset(-5000, -5000));
    expect(v.picture.right, closeTo(400, 0.001));
    expect(v.picture.bottom, closeTo(400, 0.001));
  });

  test('without zoom the picture does not pan', () {
    final v = make()..panBy(const Offset(50, 50));
    expect(v.pan, Offset.zero);
  });

  test('ensureVisible pans just enough and only when zoomed', () {
    final v = make();
    expect(v.ensureVisible(const Offset(10, 10)), isFalse);
    v.zoomBy(4, Offset.zero); // top-left area is visible
    final moved = v.ensureVisible(const Offset(700, 700), margin: 20);
    expect(moved, isTrue);
    final at = v.toView(const Offset(700, 700));
    expect(at.dx, lessThanOrEqualTo(380.001));
    expect(at.dy, lessThanOrEqualTo(380.001));
    expect(v.ensureVisible(const Offset(700, 700), margin: 20), isFalse);
  });

  test('setZoom zooms around the centre of the viewport', () {
    final v = make()..setZoom(2);
    expect(v.zoom, 2);
    expect(v.picture.center, const Offset(200, 200));
  });

  test('a new display size resets the zoom, a new viewport keeps it', () {
    final v = make()..zoomBy(2, const Offset(100, 100));
    v.configure(viewport: const Size(400, 300), remote: const Size(800, 800));
    expect(v.zoom, 2);
    v.configure(viewport: const Size(400, 300), remote: const Size(1024, 768));
    expect(v.zoom, 1);
  });

  test('without a display nothing is drawn or converted', () {
    final v = RemoteViewController()..configure(viewport: const Size(400, 400), remote: Size.zero);
    expect(v.hasPicture, isFalse);
    expect(v.picture, Rect.zero);
    expect(v.toRemote(const Offset(10, 10)), Offset.zero);
  });

  group('moving the picture freely', () {
    test('goes anywhere as long as a quarter of it stays on the screen', () {
      final v = make();
      expect(v.panBy(const Offset(1000, 0), free: true), const Offset(300, 0));
      expect(v.picture.left, 300);
      expect(v.panBy(const Offset(-2000, 0), free: true), const Offset(-600, 0));
      expect(v.picture.right, 100);
      v.panBy(const Offset(0, 5000), free: true);
      expect(v.picture.top, 300);
      v.panBy(const Offset(0, -5000), free: true);
      expect(v.picture.bottom, 100);
    });

    test('is a quarter of the viewport when the picture is larger than it', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.panBy(const Offset(9000, 0), free: true);
      // 800 wide, 400 view: the pan may go to (800 + 400) / 2 - 100 = 500.
      expect(v.pan.dx, 500);
      expect(v.picture.left, 300);
      v.panBy(const Offset(-9000, 0), free: true);
      expect(v.picture.right, 100);
    });

    test('is a quarter of the picture when the viewport is larger than it', () {
      final v = make(viewport: const Size(400, 800));
      v.panBy(const Offset(0, 9000), free: true);
      // The picture is 400 x 400 in an 800 high view: a quarter is 100 pixels.
      expect(v.picture.top, 700);
      v.panBy(const Offset(0, -9000), free: true);
      expect(v.picture.bottom, 100);
    });

    test('is marked as moved, and fits again with reset', () {
      final v = make();
      expect(v.isAdjusted, isFalse);
      v.panBy(const Offset(120, 0), free: true);
      expect(v.isZoomed, isFalse);
      expect(v.isAdjusted, isTrue);
      v.reset();
      expect(v.isAdjusted, isFalse);
      expect(v.pan, Offset.zero);
      v.zoomBy(2, Offset.zero);
      expect(v.isAdjusted, isTrue);
    });

    test('a zoom in free mode keeps the picture where it was put', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.panBy(const Offset(400, 0), free: true);
      v.zoomBy(1.5, const Offset(200, 200), free: true);
      expect(v.pan.dx, greaterThan(200), reason: 'not pulled back to the usual range');
    });

    test('a picture that is off its usual place is not pulled back, nor moved further out', () {
      final v = make()..zoomBy(2, const Offset(200, 200)); // the usual range is 200
      v.panBy(const Offset(350, 0), free: true);
      expect(v.panBy(const Offset(40, 0)), Offset.zero, reason: 'further out');
      expect(v.pan.dx, 350);
      expect(v.panBy(const Offset(-100, 0)), const Offset(-100, 0), reason: 'in is allowed');
      expect(v.pan.dx, 250);
      expect(v.panBy(const Offset(-100, 0)), const Offset(-100, 0));
      expect(v.pan.dx, 150);
      expect(v.panBy(const Offset(-1000, 0)), const Offset(-350, 0), reason: 'and then it stops');
      expect(v.pan.dx, -200);
    });

    test('a viewport change keeps it, while a plain picture is put back in range', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.panBy(const Offset(350, 0), free: true);
      v.configure(viewport: const Size(400, 300), remote: const Size(800, 800));
      expect(v.pan.dx, 350);
      final plain = make()..zoomBy(2, const Offset(200, 200));
      plain.configure(viewport: const Size(300, 400), remote: const Size(800, 800));
      expect(plain.pan.dx.abs(), lessThanOrEqualTo(plain.picture.width));
    });

    test('ensureVisible does not snap such a picture back either', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.panBy(const Offset(350, 0), free: true);
      // The picture's left edge is at x 150; a point near it on the right-hand side ...
      final moved = v.ensureVisible(const Offset(780, 400), margin: 20);
      expect(moved, isTrue);
      expect(v.pan.dx, lessThan(350));
      expect(v.pan.dx, greaterThanOrEqualTo(-200));
    });
  });

  group('what lies over the viewport', () {
    const toolbar = EdgeInsets.only(bottom: 60);

    test('the picture can go far enough to bring its bottom out from under it', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.setInsets(covered: toolbar, reach: EdgeInsets.zero);
      v.panBy(const Offset(0, -5000));
      expect(v.picture.bottom, closeTo(340, 0.001));
      v.panBy(const Offset(0, 5000));
      expect(v.picture.top, closeTo(0, 0.001), reason: 'the top has nothing over it');
      expect(v.visible, const Rect.fromLTRB(0, 0, 400, 340));
    });

    test('a picture that is as tall as the viewport can go up by as much', () {
      final v = make(viewport: const Size(400, 200), remote: const Size(800, 400))
        ..setInsets(covered: toolbar, reach: EdgeInsets.zero);
      expect(v.isZoomed, isFalse);
      expect(v.panBy(const Offset(0, -500)), const Offset(0, -60));
      expect(v.isAdjusted, isTrue);
      expect(v.panBy(const Offset(0, 500)), const Offset(0, 60), reason: 'and no further down');
      v.reset();
      expect(v.pan, Offset.zero);
    });

    test('a picture that clears it, or is narrower than the screen, stays centred', () {
      final strip = make(viewport: const Size(400, 800), remote: const Size(1600, 800))
        ..setInsets(covered: toolbar, reach: EdgeInsets.zero);
      expect(strip.panBy(const Offset(50, -50)), Offset.zero);
      expect(strip.pan, Offset.zero);
    });

    test('ensureVisible keeps a point out of it, and out of the reach of the cursor', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.setInsets(covered: toolbar, reach: const EdgeInsets.only(right: 14, bottom: 24));
      expect(v.cursorArea, const Rect.fromLTRB(0, 0, 386, 316));
      // Remote (400, 520) is view (200, 320) now; it needs to be 316 - 4 at most.
      expect(v.ensureVisible(const Offset(400, 520), margin: 4), isTrue);
      expect(v.toView(const Offset(400, 520)).dy, closeTo(312, 0.001));
      // A point that is in the area does not move it.
      expect(v.ensureVisible(const Offset(400, 520), margin: 4), isFalse);
    });

    test('a picture that fits needs no ensureVisible', () {
      final v = make(viewport: const Size(400, 800), remote: const Size(1600, 800));
      expect(v.ensureVisible(const Offset(800, 790)), isFalse);
      expect(v.canPanBy(const Offset(0, -10)), isFalse);
    });

    test('taking it away puts a plain picture back in range, but not one moved freely', () {
      final v = make()..zoomBy(2, const Offset(200, 200));
      v.setInsets(covered: toolbar, reach: EdgeInsets.zero);
      v.panBy(const Offset(0, -5000));
      expect(v.pan.dy, -260);
      v.setInsets(covered: EdgeInsets.zero, reach: EdgeInsets.zero);
      expect(v.pan.dy, -200);

      final free = make()..zoomBy(2, const Offset(200, 200));
      free.setInsets(covered: toolbar, reach: EdgeInsets.zero);
      free.panBy(const Offset(0, -300), free: true);
      free.setInsets(covered: EdgeInsets.zero, reach: EdgeInsets.zero);
      expect(free.pan.dy, -300);
    });

    test('a room that is too small is kept to a quarter of the viewport at least', () {
      final v = make()
        ..setInsets(covered: const EdgeInsets.only(bottom: 900), reach: EdgeInsets.zero);
      expect(v.visible.height, 100);
      expect(v.cursorArea.height, greaterThanOrEqualTo(100));
    });
  });
}
