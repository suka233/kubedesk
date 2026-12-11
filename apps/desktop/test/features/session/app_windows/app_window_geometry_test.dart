import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_geometry.dart';

import '_seamless_harness.dart';

/// A window that the picture of its stream shows with a menu that reaches out of it:
/// 100 pixels to the left, and 50 below.
AppViewWindow _shown() => const AppViewWindow(
  windowId: 1,
  kind: AppViewWindowKind.normal,
  widthPx: 800,
  heightPx: 600,
  widthPoints: 400,
  heightPoints: 300,
  xPoints: 40,
  yPoints: 24,
  captureXPx: -100,
  captureYPx: 0,
  captureWidthPx: 900,
  captureHeightPx: 650,
  streamId: 5,
);

void main() {
  group('where things are in the picture of a stream', () {
    test('a window is the part of the picture its content is', () {
      expect(windowRegionInPicture(_shown()), const Rect.fromLTWH(100, 0, 800, 600));
    });

    test('a window with no capture rectangle is all of its picture', () {
      final plain = window(1);
      expect(plain.captureRect, plain.contentRect);
      expect(windowRegionInPicture(plain), plain.contentRect);
    });

    test('a menu is the part of the picture it stands at', () {
      // 25 points left of the window and 125 down, in a window at two pixels to the point.
      final menu = popup(7, parent: 1, x: 40 - 25, y: 24 + 125, width: 300, height: 150);
      expect(_shown().contentRectOf(menu), const Rect.fromLTWH(-50, 250, 300, 150));
      expect(popupRegionInPicture(_shown(), menu), const Rect.fromLTWH(50, 250, 300, 150));
    });

    test('a window of points and pixels has its scale', () {
      expect(_shown().pixelsPerPoint, 2);
      expect(window(1).pixelsPerPoint, 2);
      const none = AppViewWindow(
        windowId: 3,
        kind: AppViewWindowKind.normal,
        widthPx: 10,
        heightPx: 10,
      );
      expect(none.pixelsPerPoint, 1);
    });
  });

  group('which menus need a window of their own', () {
    final parent = window(1, width: 800, height: 600);

    test('inside the window: none', () {
      expect(popupReachesOut(parent, popup(7, parent: 1, x: 100, y: 60)), isFalse);
      // Right up to the edges is still inside.
      expect(
        popupReachesOut(parent, popup(7, parent: 1, x: 40, y: 24, width: 800, height: 600)),
        isFalse,
      );
    });

    test('out of any side: one', () {
      expect(popupReachesOut(parent, popup(7, parent: 1, x: 30, y: 60)), isTrue, reason: 'left');
      expect(popupReachesOut(parent, popup(7, parent: 1, x: 100, y: 10)), isTrue, reason: 'top');
      expect(popupReachesOut(parent, popup(7, parent: 1, x: 380, y: 60)), isTrue, reason: 'right');
      expect(
        popupReachesOut(parent, popup(7, parent: 1, x: 100, y: 300)),
        isTrue,
        reason: 'bottom',
      );
    });

    test('they are picked out of the children of a window', () {
      final inside = popup(7, parent: 1, x: 100, y: 60);
      final out = popup(8, parent: 1, x: 100, y: 300);
      expect(popupsReachingOut(parent, [inside, out]), [out]);
    });

    test('where a menu is on the screen follows its window', () {
      final menu = popup(8, parent: 1, x: 100, y: 300);
      expect(
        popupScreenPosition(const Offset(500, 300), parent, menu),
        const Offset(500 + 120, 300 + 552),
      );
    });
  });

  group('the pointer', () {
    test('a position of the window is in the other computer\'s pixels', () {
      expect(hostPoint(const Offset(50, 40), 2), (100, 80));
      expect(hostPoint(const Offset(50.4, 40.6), 1.5), (76, 61));
    });

    test('a menu\'s window has its place in the window of the menu', () {
      expect(hostPoint(const Offset(10, 10), 2, origin: const Offset(-50, 250)), (-30, 270));
    });

    test('only the top of the window may be a title bar', () {
      final w = window(1);
      expect(mayBeTitleBar(w, 0), isTrue);
      expect(mayBeTitleBar(w, 127), isTrue);
      expect(mayBeTitleBar(w, 128), isFalse);
      expect(mayBeTitleBar(w, -3), isFalse);
    });
  });

  group('the corners', () {
    test('use 16 points when the other computer does not report a radius', () {
      expect(appWindowCornerPx(window(1)), 32);
      expect(appWindowCornerPx(window(1, radius: 10)), 20);
      expect(appPopupCornerPx(window(1)), 16);
    });
  });

  group('the picture stretched to the view', () {
    // 800 by 600 pixels of content: 400 by 300 where there are two pixels to the pixel.
    test('is not where the view is as large as the content', () {
      expect(windowStretchOf(const Size(400, 300), window(1), 2), const Offset(1, 1));
      expect(windowStretchOf(const Size(800, 600), window(1), 1), const Offset(1, 1));
    });

    test('is not where the view is a pixel and a half off: the sizes only round', () {
      expect(windowStretchOf(const Size(400.7, 299.3), window(1), 2), const Offset(1, 1));
      expect(windowStretchOf(const Size(400.76, 300), window(1), 2).dx, isNot(1));
    });

    test('is how much larger or smaller the view is, across and down by their own', () {
      expect(windowStretchOf(const Size(600, 300), window(1), 2), const Offset(1.5, 1));
      expect(windowStretchOf(const Size(400, 150), window(1), 2), const Offset(1, 0.5));
      expect(windowStretchOf(const Size(200, 450), window(1), 2), const Offset(0.5, 1.5));
    });

    test('is nothing where there is nothing to go by', () {
      expect(windowStretchOf(Size.zero, window(1), 2), const Offset(1, 1));
      expect(windowStretchOf(const Size(400, 300), window(1), 0), const Offset(1, 1));
    });
  });
}
