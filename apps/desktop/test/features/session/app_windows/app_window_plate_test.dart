import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_plate.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../_harness.dart';
import '_seamless_harness.dart';
import '_sharing_badge.dart';

final _boundary = GlobalKey();

/// The window buttons of the window the mock draws, as the other computer would report
/// them: three discs of twelve points, the first at 14.
const _buttonsAt = Rect.fromLTWH(8, 9, 52, 12);
const _titleBarAt = Rect.fromLTWH(0, 0, 400, 30);

/// The window as it is with the system's title bar and buttons.
AppViewWindow _withButtons({
  int id = 1,
  bool active = false,
  Rect? buttons = _buttonsAt,
  double radius = 0,
}) => window(id, active: active, radius: radius, titleBar: _titleBarAt, buttons: buttons);

/// The mock title bar's colour.
const _lightBar = Color(0xFFEDEDEF);
const _darkBar = Color(0xFF2B2B2E);

/// The window with remote id [id] in a view as large as it is: 800 by 600 pixels, at
/// [ratio] pixels to the logical pixel.
Future<void> _pump(
  WidgetTester tester,
  SeamlessRig rig,
  int id, {
  Widget Function(Widget view)? frame,
  double ratio = 2,
}) async {
  final logical = Size(800 / ratio, 600 / ratio);
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = const Size(800, 600);
  addTearDown(tester.view.reset);
  final w = rig.windows.windowById(id)!;
  Widget view = SizedBox(
    width: logical.width,
    height: logical.height,
    child: AppWindowView(windows: rig.windows, window: w),
  );
  if (frame != null) view = frame(view);
  await tester.pumpWidget(
    SessionHarness(
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(key: _boundary, child: view),
      ),
    ),
  );
  await settle(tester);
}

Future<SeamlessRig> _rig(
  WidgetTester tester,
  List<AppViewWindow> windows, {
  SeamlessMac? session,
}) async {
  final rig = SeamlessRig.create(session: session);
  await rig.open(tester);
  await rig.list(tester, windows);
  return rig;
}

/// A Mac that draws its sharing badge, with a window drawn light or dark.
BadgeMac _badgeMac({bool dark = false}) => BadgeMac(
  appView: MockAppViewOptions(initialWindows: const [], windowsDark: dark),
  dark: dark,
);

/// What the other computer was sent as input.
List<String> _input(SeamlessRig rig) => [
  for (final (_, x, y, event) in rig.session.appViewPointerLog)
    switch (event) {
      AppViewPointerMove() => 'move $x,$y',
      AppViewPointerButton(:final button, :final down) =>
        '${button.name} ${down ? 'down' : 'up'} $x,$y',
      AppViewPointerWheel(:final dx, :final dy) => 'wheel $x,$y by $dx,$dy',
    },
];

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: at);
  addTearDown(gesture.removePointer);
  await tester.pump();
  return gesture;
}

/// The picture of the view in physical pixels.
class _Shot {
  _Shot(this.bytes, this.width);

  final ByteData bytes;
  final int width;

  Color at(int x, int y) {
    final i = (y * width + x) * 4;
    return Color.fromARGB(
      bytes.getUint8(i + 3),
      bytes.getUint8(i),
      bytes.getUint8(i + 1),
      bytes.getUint8(i + 2),
    );
  }
}

Future<_Shot> _shot(WidgetTester tester) async {
  final ratio = tester.view.devicePixelRatio;
  final bytes = (await tester.runAsync<ByteData>(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: ratio);
    return (await image.toByteData())!;
  }))!;
  return _Shot(bytes, tester.view.physicalSize.width.round());
}

bool _near(Color a, Color b, [int by = 3]) =>
    (a.r * 255 - b.r * 255).abs() <= by &&
    (a.g * 255 - b.g * 255).abs() <= by &&
    (a.b * 255 - b.b * 255).abs() <= by;

/// The pixels (physical) in which the badge is: what it leaves of a flat title bar, if it is
/// not covered.
Iterable<(int, int)> _badgePixels({required double radiusPoints}) sync* {
  const s = 2;
  final shape = RRect.fromRectAndRadius(
    const Rect.fromLTWH(0, 0, 800, 600).deflate(2),
    Radius.circular(radiusPoints * s),
  );
  for (var y = (kSharingBadge.top * s).floor(); y < (kSharingBadge.bottom * s).ceil(); y++) {
    for (var x = (kSharingBadge.left * s).floor(); x < (kSharingBadge.right * s).ceil(); x++) {
      if (shape.contains(Offset(x + 0.5, y + 0.5))) yield (x, y);
    }
  }
}

void main() {
  group('where the plate is', () {
    test('there is no plate where the other computer does not say where the buttons are', () {
      expect(AppWindowPlateLayout.of(window(1), 2), isNull);
      expect(AppWindowPlateLayout.of(_withButtons(buttons: null), 2), isNull);
    });

    test('the points of the other computer are scaled to the pixels of this screen', () {
      // Two pixels to the point there.
      final sharp = AppWindowPlateLayout.of(_withButtons(), 2)!;
      // A screen that has one and a half pixels to the logical pixel: a point is 4/3 of one.
      final wide = AppWindowPlateLayout.of(_withButtons(), 1.5)!;
      expect(wide.plate.right, closeTo(sharp.plate.right * 4 / 3, 1e-9));
    });

    test('the plate is stretched with the picture, and is as it was where there is no stretch', () {
      final plain = AppWindowPlateLayout.of(_withButtons(), 2)!;
      expect(AppWindowPlateLayout.of(_withButtons(), 2, stretch: const Offset(1, 1)), plain);
      final stretched = AppWindowPlateLayout.of(
        _withButtons(),
        2,
        stretch: const Offset(1.5, 0.5),
      )!;
      expect(stretched.plate.left, closeTo(plain.plate.left * 1.5, 1e-9));
      expect(stretched.plate.right, closeTo(plain.plate.right * 1.5, 1e-9));
      expect(stretched.plate.top, closeTo(plain.plate.top * 0.5, 1e-9));
      expect(stretched.plate.bottom, closeTo(plain.plate.bottom * 0.5, 1e-9));
      expect(stretched.sampleX, closeTo(plain.sampleX * 1.5, 1e-9));
      expect(stretched.sampleY, closeTo(plain.sampleY * 0.5, 1e-9));
    });

    for (final ratio in [1.0, 1.25, 1.5, 2.0, 3.0]) {
      test('the plate covers the badge and the buttons at $ratio pixels to the pixel', () {
        final info = _withButtons();
        final k = info.pixelsPerPoint / ratio;
        final layout = AppWindowPlateLayout.of(info, ratio)!;
        final badge = Rect.fromLTRB(
          kSharingBadge.left * k,
          kSharingBadge.top * k,
          kSharingBadge.right * k,
          kSharingBadge.bottom * k,
        );
        expect(layout.plate.left, lessThanOrEqualTo(badge.left));
        expect(layout.plate.top, lessThanOrEqualTo(badge.top));
        expect(layout.plate.right, greaterThanOrEqualTo(badge.right));
        expect(layout.plate.bottom, greaterThanOrEqualTo(badge.bottom));
        // And the buttons that are under the badge.
        final buttons = Rect.fromLTRB(
          _buttonsAt.left * k,
          _buttonsAt.top * k,
          _buttonsAt.right * k,
          _buttonsAt.bottom * k,
        );
        expect(layout.plate.expandToInclude(buttons), layout.plate);
        // And it ends with the title bar, not below it.
        expect(layout.plate.bottom, lessThanOrEqualTo(_titleBarAt.bottom * k));
        // Inside the window, away from its edges.
        final size = Size(info.widthPx / ratio, info.heightPx / ratio);
        expect(layout.plate.left, greaterThanOrEqualTo(3));
        expect(layout.plate.right, lessThanOrEqualTo(size.width - 3));
      });
    }

    for (final radius in [8.0, 16.0, 20.0, 26.0]) {
      test('the row the plate is painted from is inside the corner of $radius points', () {
        final layout = AppWindowPlateLayout.of(_withButtons(), 2)!;
        final shape = RRect.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 400, 300),
          Radius.circular(radius),
        );
        // Above the plate, and not on the very edge of the window.
        expect(layout.sampleY, lessThan(layout.plate.top));
        expect(layout.sampleY, greaterThanOrEqualTo(2.5));
        // The row is taken from where the window is, to the end of the plate.
        expect(shape.contains(Offset(layout.sampleX, layout.sampleY)), isTrue);
        expect(shape.contains(Offset(layout.plate.right, layout.sampleY)), isTrue);
        expect(layout.sampleX, lessThan(layout.plate.right));
      });
    }

    test('a title bar that ends below the badge ends the plate; one that ends in it does not', () {
      AppViewWindow barOf(double bottom) => window(
        1,
        titleBar: Rect.fromLTWH(0, 0, 400, bottom),
        buttons: const Rect.fromLTWH(8, 9, 52, 12),
      );
      expect(AppWindowPlateLayout.of(barOf(40), 2)!.plate.bottom, closeTo(30.5, 1e-9));
      expect(AppWindowPlateLayout.of(barOf(34), 2)!.plate.bottom, closeTo(30.5, 1e-9));
      // The line the title bar ends in is not painted over.
      expect(AppWindowPlateLayout.of(barOf(31), 2)!.plate.bottom, closeTo(30, 1e-9));
      // The badge is covered whatever the title bar says.
      expect(AppWindowPlateLayout.of(barOf(20), 2)!.plate.bottom, closeTo(29, 1e-9));
    });
  });

  group('the plate over the sharing badge', () {
    for (final dark in [false, true]) {
      final tag = dark ? 'dark' : 'light';
      final bar = dark ? _darkBar : _lightBar;

      seamlessTest('leaves nothing of the badge on a $tag title bar', (tester) async {
        final rig = await _rig(tester, [
          _withButtons(active: true),
        ], session: _badgeMac(dark: dark));
        await _pump(tester, rig, 1);
        final shot = await _shot(tester);
        final left = <String>[];
        for (final (x, y) in _badgePixels(radiusPoints: 16)) {
          final c = shot.at(x, y);
          if (!_near(c, bar, 2)) left.add('$x,$y is $c');
        }
        expect(left, isEmpty, reason: 'the badge shows at ${left.take(5).join('; ')}');
        // Nor is there a patch: the title bar is the same colour a little way out of the plate.
        // (Inside the plate, and a little way outside it above and to the right.)
        for (final (x, y) in [
          (150, 16),
          (150, 40),
          (80, 50),
          (12, 44),
          (170, 16),
          (170, 40),
          (60, 6),
        ]) {
          expect(_near(shot.at(x, y), bar, 2), isTrue, reason: 'pixel $x,$y is ${shot.at(x, y)}');
        }
      });

      seamlessTest('is not there to be seen where the window has no buttons ($tag)', (
        tester,
      ) async {
        // The same window, without a place for the buttons: the badge is on it.
        final rig = await _rig(
          tester,
          [_withButtons(active: true, buttons: null)],
          session: _badgeMac(dark: dark),
        );
        await _pump(tester, rig, 1);
        final shot = await _shot(tester);
        final shown = [
          for (final (x, y) in _badgePixels(radiusPoints: 16))
            if (!_near(shot.at(x, y), bar, 2)) (x, y),
        ];
        expect(shown.length, greaterThan(2000), reason: 'a test that finds the badge uncovered');
      });
    }

    seamlessTest('follows a window whose corners are rounder than the default', (tester) async {
      final rig = await _rig(
        tester,
        [_withButtons(active: true, radius: 26)],
        session: BadgeMac(
          appView: const MockAppViewOptions(initialWindows: [], windowCornerRadiusPoints: 26),
        ),
      );
      await _pump(tester, rig, 1);
      final shot = await _shot(tester);
      final left = [
        for (final (x, y) in _badgePixels(radiusPoints: 26))
          if (!_near(shot.at(x, y), _lightBar, 2)) '$x,$y is ${shot.at(x, y)}',
      ];
      expect(left, isEmpty);
    });

    seamlessTest('is also right where a pixel of the screen is not a pixel of the picture', (
      tester,
    ) async {
      // One and a half pixels of the screen to the logical pixel: the plate and the window
      // are on fractions of a logical pixel, and the picture is still drawn pixel for pixel.
      final rig = await _rig(tester, [_withButtons(active: true)], session: _badgeMac());
      await _pump(tester, rig, 1, ratio: 1.5);
      final shot = await _shot(tester);
      final left = [
        for (final (x, y) in _badgePixels(radiusPoints: 16))
          if (!_near(shot.at(x, y), _lightBar, 2)) '$x,$y is ${shot.at(x, y)}',
      ];
      expect(left, isEmpty, reason: 'the badge shows at ${left.take(5).join('; ')}');
    });

    seamlessTest('is not there while the window has no picture to take the colour from', (
      tester,
    ) async {
      final rig = await _rig(tester, [
        window(1, stream: null, titleBar: _titleBarAt, buttons: _buttonsAt),
      ]);
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-window-badge-cover')), findsNothing);
    });

    seamlessTest('does not draw buttons: the window\'s own are under it, and it is not a toolbar', (
      tester,
    ) async {
      final rig = await _rig(tester, [_withButtons(active: true)], session: _badgeMac());
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-window-buttons')), findsNothing);
      for (final key in ['app-window-close', 'app-window-minimize', 'app-window-zoom']) {
        expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
      }
      // Where the red one was is the colour of the title bar.
      final shot = await _shot(tester);
      expect(_near(shot.at(28, 30), _lightBar, 2), isTrue, reason: 'it is ${shot.at(28, 30)}');
      expect(_near(shot.at(68, 30), _lightBar, 2), isTrue);
      expect(_near(shot.at(108, 30), _lightBar, 2), isTrue);
    });
  });

  group('a press on the plate', () {
    // On the plate, and on none of the buttons: just above the first one.
    const gap = Offset(14, 5);

    seamlessTest('moves the window like the title bar does, and sends nothing', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)], session: _badgeMac());
      await _pump(tester, rig, 1);
      rig.session.appViewPointerLog.clear();
      final mouse = await _mouse(tester, const Offset(200, 200));
      await mouse.moveTo(gap);
      await mouse.down(gap);
      await mouse.moveTo(gap + const Offset(40, 30));
      await settle(tester);
      expect(rig.host.calls, contains('drag:${rig.view(1)}'));
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
      await settle(tester);
      expect(_input(rig).where((e) => e.contains('down') || e.contains('up')), isEmpty);
    });

    seamlessTest('is not a click on the badge: nothing is sent for a click, a move or a wheel', (
      tester,
    ) async {
      final rig = await _rig(tester, [_withButtons(active: true)], session: _badgeMac());
      await _pump(tester, rig, 1);
      rig.session.appViewPointerLog.clear();
      final mouse = await _mouse(tester, const Offset(200, 200));
      await mouse.moveTo(gap);
      await mouse.moveTo(gap + const Offset(3, 1));
      await mouse.down(gap);
      await mouse.up();
      await tester.sendEventToBinding(
        const PointerScrollEvent(position: gap, scrollDelta: Offset(0, 12)),
      );
      final right = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.down(gap);
      await right.up();
      await settle(tester);
      expect(_input(rig), isEmpty);
    });

    seamlessTest('two of them maximize the window, as on the title bar', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1);
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(gap);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await settle(tester);
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.maximized);
    });

    seamlessTest('just outside the plate is the window\'s again', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1);
      rig.session.appViewPointerLog.clear();
      // To the right of the plate, in the window's title bar.
      await tester.tapAt(const Offset(120, 40));
      await settle(tester);
      expect(_input(rig), containsAllInOrder(['left down 240,80', 'left up 240,80']));
    });
  });
}
