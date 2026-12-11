import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_view_toolbar.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_buttons.dart';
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

/// Where the discs of the three buttons are, in logical pixels (the window is two pixels to
/// the point and so is the screen).
Offset _disc(int index) => Offset(14.0 + 20 * index, 15);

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

/// The pixels (physical) in which the badge is, and nothing of the buttons is drawn: what
/// the badge leaves of a flat title bar, if it is not covered.
Iterable<(int, int)> _badgePixels({required double radiusPoints}) sync* {
  const s = 2;
  final shape = RRect.fromRectAndRadius(
    const Rect.fromLTWH(0, 0, 800, 600).deflate(2),
    Radius.circular(radiusPoints * s),
  );
  for (var y = (kSharingBadge.top * s).floor(); y < (kSharingBadge.bottom * s).ceil(); y++) {
    for (var x = (kSharingBadge.left * s).floor(); x < (kSharingBadge.right * s).ceil(); x++) {
      // Not under a button.
      final under = [for (var i = 0; i < 3; i++) _disc(i) * 2.0].any(
        (c) => (Offset(x + 0.5, y + 0.5) - c).distance <= 14,
      );
      if (!under && shape.contains(Offset(x + 0.5, y + 0.5))) yield (x, y);
    }
  }
}

void main() {
  group('where the buttons and the plate are', () {
    test('there is nothing where the other computer does not say where the buttons are', () {
      expect(AppWindowButtonsLayout.of(window(1), 2), isNull);
      expect(AppWindowButtonsLayout.of(_withButtons(buttons: null), 2), isNull);
    });

    test('the points of the other computer are scaled to the pixels of this screen', () {
      // Two pixels to the point there.
      final sharp = AppWindowButtonsLayout.of(_withButtons(), 2)!;
      expect(sharp.buttons, _buttonsAt);
      // A screen that has one and a half pixels to the logical pixel: a point is 4/3 of one.
      final wide = AppWindowButtonsLayout.of(_withButtons(), 1.5)!;
      expect(wide.buttons.left, closeTo(8 * 4 / 3, 1e-9));
      expect(wide.buttons.width, closeTo(52 * 4 / 3, 1e-9));
      expect(wide.diameter, closeTo(12 * 4 / 3, 1e-9));
    });

    test('the buttons are the three discs, evenly spaced across the box', () {
      final layout = AppWindowButtonsLayout.of(_withButtons(), 2)!;
      expect(
        [for (var i = 0; i < 3; i++) layout.button(i).center],
        [
          _disc(0),
          _disc(1),
          _disc(2),
        ],
      );
      expect(layout.diameter, 12);
      for (var i = 0; i < 3; i++) {
        expect(layout.buttons.expandToInclude(layout.button(i)), layout.buttons);
      }
    });

    test('the buttons are twelve points across, also where the box that is reported is taller', () {
      final layout = AppWindowButtonsLayout.of(
        window(1, titleBar: _titleBarAt, buttons: const Rect.fromLTWH(7, 6, 54, 16)),
        2,
      )!;
      expect(layout.diameter, 12);
      expect(layout.button(0).center, const Offset(13, 14));
      expect(layout.button(2).center, const Offset(55, 14));
    });

    for (final ratio in [1.0, 1.25, 1.5, 2.0, 3.0]) {
      test('the plate covers the badge and the buttons at $ratio pixels to the pixel', () {
        final info = _withButtons();
        final k = info.pixelsPerPoint / ratio;
        final layout = AppWindowButtonsLayout.of(info, ratio)!;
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
        expect(layout.plate.expandToInclude(layout.buttons), layout.plate);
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
        final layout = AppWindowButtonsLayout.of(_withButtons(), 2)!;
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
      expect(AppWindowButtonsLayout.of(barOf(40), 2)!.plate.bottom, closeTo(30.5, 1e-9));
      expect(AppWindowButtonsLayout.of(barOf(34), 2)!.plate.bottom, closeTo(30.5, 1e-9));
      // The line the title bar ends in is not painted over.
      expect(AppWindowButtonsLayout.of(barOf(31), 2)!.plate.bottom, closeTo(30, 1e-9));
      // The badge is covered whatever the title bar says.
      expect(AppWindowButtonsLayout.of(barOf(20), 2)!.plate.bottom, closeTo(29, 1e-9));
    });
  });

  group('the buttons', () {
    seamlessTest('are not there for a window that does not say where its buttons are', (
      tester,
    ) async {
      final rig = await _rig(tester, [_withButtons(buttons: null)], session: _badgeMac());
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-window-buttons')), findsNothing);
      expect(find.byKey(const ValueKey('app-window-badge-cover')), findsNothing);
    });

    seamlessTest('close, minimize and zoom each ask for what they are for', (tester) async {
      final rig = await _rig(tester, [_withButtons(), _withButtons(id: 2)]);
      await _pump(tester, rig, 1);
      final view = rig.view(1);
      final local = rig.windows.windowById(1)!;

      await tester.tapAt(_disc(2));
      await settle(tester);
      expect(rig.host.remoteAppStates[view], RemoteAppWindowState.maximized);
      expect(local.maximized, isTrue);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
      // The same button puts it back.
      await tester.tapAt(_disc(2));
      await settle(tester);
      expect(rig.host.remoteAppStates[view], RemoteAppWindowState.normal);

      await tester.tapAt(_disc(1));
      await settle(tester);
      expect(rig.host.remoteAppStates[view], RemoteAppWindowState.minimized);
      expect(rig.session.appViewWindowLog, isNot(contains('minimize 1')));
      expect(rig.windows.windowById(1), isNotNull, reason: 'minimizing keeps the window');

      await tester.tapAt(_disc(0));
      await settle(tester);
      expect(rig.windows.windowById(1), isNull);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
      expect(rig.windows.windowById(2), isNotNull, reason: 'only this window is closed');
    });

    seamlessTest('what is pressed on them is not sent to the other computer', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.appViewPointerLog.clear();
      final mouse = await _mouse(tester, const Offset(200, 200));
      for (var i = 0; i < 3; i++) {
        await mouse.moveTo(_disc(i));
        await mouse.down(_disc(i));
        await mouse.up();
      }
      await settle(tester);
      expect(
        rig.session.appViewPointerLog.where((e) => e.$4 is AppViewPointerButton),
        isEmpty,
        reason: 'the pointer is not the window\'s over the buttons',
      );
    });

    seamlessTest('let go away from the button, nothing is done; on it, it is', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1);
      final mouse = await _mouse(tester, const Offset(200, 200));
      await mouse.moveTo(_disc(0));
      await mouse.down(_disc(0));
      await mouse.moveTo(const Offset(200, 200));
      await mouse.up();
      await settle(tester);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
      await mouse.moveTo(_disc(0));
      await mouse.down(_disc(0));
      await mouse.moveTo(_disc(0) + const Offset(2, 2));
      await mouse.up();
      await settle(tester);
      expect(rig.windows.windowById(1), isNull);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
    });

    seamlessTest('are spoken as what they do', (tester) async {
      final handle = tester.ensureSemantics();
      final rig = await _rig(tester, [_withButtons()]);
      await _pump(tester, rig, 1);
      expect(find.bySemanticsLabel('Close window'), findsOneWidget);
      expect(find.bySemanticsLabel('Minimize window'), findsOneWidget);
      expect(find.bySemanticsLabel('Maximize window'), findsOneWidget);
      await tester.tapAt(_disc(2));
      await settle(tester);
      expect(find.bySemanticsLabel('Restore window size'), findsOneWidget);
      handle.dispose();
    });

    seamlessTest('are coloured while the window is in use, grey while it is not', (tester) async {
      final rig = await _rig(tester, [_withButtons()]);
      await _pump(tester, rig, 1);
      // Not the window the user is in.
      var shot = await _shot(tester);
      for (var i = 0; i < 3; i++) {
        final c = shot.at(_disc(i).dx.round() * 2, _disc(i).dy.round() * 2);
        expect((c.r - c.g).abs() * 255, lessThan(4), reason: 'button $i is grey, it is $c');
        expect(c.r * 255, inInclusiveRange(150, 225));
      }
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      shot = await _shot(tester);
      expect(shot.at(28, 30), const Color(0xFFFF5F57));
      expect(shot.at(68, 30), const Color(0xFFFEBC2E));
      expect(shot.at(108, 30), const Color(0xFF28C840));
    });

    seamlessTest('show their symbols while the pointer is over any of them', (tester) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      var shot = await _shot(tester);
      expect(shot.at(28, 30), const Color(0xFFFF5F57), reason: 'no symbol without the pointer');
      // Over the middle one: the symbols show on all three.
      final mouse = await _mouse(tester, const Offset(200, 200));
      await mouse.moveTo(_disc(1));
      await tester.pump();
      shot = await _shot(tester);
      // The crossing of the cross, the bar of the minus.
      expect(shot.at(28, 30).r * 255, lessThan(130), reason: 'a cross on the red one');
      expect(shot.at(68, 30).r * 255, lessThan(190), reason: 'a minus on the yellow one');
      // A corner triangle of the green one.
      expect(shot.at(113, 25).g * 255, lessThan(160), reason: 'a symbol on the green one');
      await mouse.moveTo(const Offset(200, 200));
      await tester.pump();
      shot = await _shot(tester);
      expect(shot.at(28, 30), const Color(0xFFFF5F57));
    });

    seamlessTest('go coloured under the pointer in a window that is not in use', (tester) async {
      final rig = await _rig(tester, [_withButtons()]);
      await _pump(tester, rig, 1);
      final mouse = await _mouse(tester, const Offset(200, 200));
      await mouse.moveTo(_disc(0));
      await tester.pump();
      final shot = await _shot(tester);
      expect(shot.at(68, 30).r * 255, lessThan(190));
      expect(shot.at(68, 30).g * 255, lessThan(190), reason: 'the yellow one has its symbol');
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

    seamlessTest('does not take part when the window is paused: only the buttons are', (
      tester,
    ) async {
      final rig = await _rig(tester, [
        window(1, stream: null, titleBar: _titleBarAt, buttons: _buttonsAt),
      ]);
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-window-badge-cover')), findsNothing);
      expect(find.byKey(const ValueKey('app-window-close')), findsOneWidget);
      await tester.tapAt(_disc(0));
      await settle(tester);
      expect(rig.windows.windowById(1), isNull);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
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

  group('the toolbar of a window of its own', () {
    /// What Windows puts over the top of a window: the frame that resizes it. The pointer
    /// over it never reaches the window's picture.
    Widget frame(Widget view) => Stack(
      children: [
        view,
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 8,
          child: MouseRegion(child: Listener(behavior: HitTestBehavior.opaque)),
        ),
      ],
    );

    bool out(WidgetTester tester) {
      final opacity = find.ancestor(
        of: find.byKey(const ValueKey('app-view-toolbar')),
        matching: find.byType(AnimatedOpacity),
      );
      return tester.widget<AnimatedOpacity>(opacity.first).opacity > 0.5;
    }

    Future<SeamlessRig> open(WidgetTester tester, {bool framed = true}) async {
      final rig = await _rig(tester, [_withButtons(active: true)]);
      await _pump(tester, rig, 1, frame: framed ? frame : null);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      // The first time, it shows itself for a moment; let that pass.
      await tester.pump(kAppViewIntroTime + const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(out(tester), isFalse);
      return rig;
    }

    Offset zone(WidgetTester tester) =>
        tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone')));

    seamlessTest('the strip is below the frame, and the toolbar comes out when the pointer rests', (
      tester,
    ) async {
      await open(tester);
      final strip = find.byKey(const ValueKey('app-view-reveal-zone'));
      expect(tester.getTopLeft(strip).dy, greaterThan(8), reason: 'the frame is 8 pixels');
      expect(tester.getTopLeft(strip).dy, kAppWindowEdgeGuard);
      expect(tester.getCenter(strip).dx, 200);
      final mouse = await _mouse(tester, const Offset(60, 200));
      await mouse.moveTo(zone(tester));
      await tester.pump(const Duration(milliseconds: 300));
      expect(out(tester), isFalse, reason: 'not yet');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(out(tester), isTrue);
      // Going away puts it away.
      await mouse.moveTo(const Offset(60, 250));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(out(tester), isFalse);
    });

    seamlessTest(
      'the pointer over the frame never gets there: the old strip could not be rested in',
      (
        tester,
      ) async {
        await open(tester);
        final mouse = await _mouse(tester, const Offset(60, 200));
        // The middle of the top 6 pixels: under the frame.
        await mouse.moveTo(const Offset(200, 3));
        await tester.pump(const Duration(seconds: 2));
        expect(out(tester), isFalse);
        // The strip is where the window's picture is.
        await mouse.moveTo(zone(tester));
        await tester.pump(const Duration(seconds: 1));
        expect(out(tester), isTrue);
      },
    );

    seamlessTest('is the same where nothing is over the top edge', (tester) async {
      await open(tester, framed: false);
      final mouse = await _mouse(tester, const Offset(60, 200));
      await mouse.moveTo(zone(tester));
      await tester.pump(const Duration(seconds: 1));
      expect(out(tester), isTrue);
    });

    seamlessTest('passing through the strip is not resting in it', (tester) async {
      await open(tester);
      final mouse = await _mouse(tester, const Offset(60, 200));
      await mouse.moveTo(zone(tester));
      await tester.pump(const Duration(milliseconds: 120));
      await mouse.moveTo(const Offset(200, 120));
      await tester.pump(const Duration(seconds: 2));
      expect(out(tester), isFalse);
    });

    seamlessTest('moving about in the strip is not resting in it either', (tester) async {
      await open(tester);
      final mouse = await _mouse(tester, const Offset(60, 200));
      var at = zone(tester) - const Offset(100, 0);
      await mouse.moveTo(at);
      for (var i = 0; i < 6; i++) {
        at += const Offset(30, 0);
        await tester.pump(const Duration(milliseconds: 200));
        await mouse.moveTo(at);
      }
      expect(out(tester), isFalse, reason: 'it moved for 1.2 seconds');
      // A tremor of the hand is still resting.
      await mouse.moveTo(at + const Offset(2, 1));
      await tester.pump(const Duration(milliseconds: 250));
      await mouse.moveTo(at + const Offset(-1, 2));
      await tester.pump(const Duration(milliseconds: 250));
      expect(out(tester), isTrue);
    });

    seamlessTest('dragging the title bar there still drags the window, and is not resting', (
      tester,
    ) async {
      final rig = await open(tester);
      final mouse = await _mouse(tester, const Offset(60, 200));
      await mouse.moveTo(zone(tester) + const Offset(-60, 0));
      await mouse.down(zone(tester) + const Offset(-60, 0));
      await mouse.moveTo(zone(tester) + const Offset(-20, 30));
      await tester.pump(const Duration(seconds: 1));
      expect(rig.host.calls, contains('drag:${rig.view(1)}'));
      expect(out(tester), isFalse);
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
      await tester.pump(const Duration(seconds: 2));
    });

    seamlessTest(
      'after a press in the strip it stays away until the pointer has left and come back',
      (
        tester,
      ) async {
        await open(tester);
        final mouse = await _mouse(tester, const Offset(60, 200));
        await mouse.moveTo(zone(tester));
        await mouse.down(zone(tester));
        await mouse.up();
        // Resting where the title bar was just let go of: not a reason to cover it.
        await tester.pump(const Duration(seconds: 2));
        expect(out(tester), isFalse);
        await mouse.moveTo(const Offset(200, 120));
        await tester.pump(const Duration(milliseconds: 100));
        await mouse.moveTo(zone(tester));
        await tester.pump(const Duration(seconds: 1));
        expect(out(tester), isTrue);
      },
    );

    seamlessTest('the shortcut brings it out, wherever the pointer is', (tester) async {
      await open(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 400));
      expect(out(tester), isTrue);
      // And Esc puts it away.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 400));
      expect(out(tester), isFalse);
    });

    seamlessTest(
      'in a narrow window the toolbar keeps off the buttons, in a wide one it is in the middle',
      (
        tester,
      ) async {
        final rig = await _rig(tester, [_withButtons(active: true)]);
        final plateRight = AppWindowButtonsLayout.of(
          rig.windows.windowById(1)!.info,
          2,
        )!.plate.right;
        final mouse = await _mouse(tester, const Offset(60, 280));
        Future<Rect> reveal(double ratio) async {
          await mouse.moveTo(const Offset(60, 280));
          await _pump(tester, rig, 1, ratio: ratio);
          rig.host.activatedBy(rig.view(1));
          await settle(tester);
          await mouse.moveTo(zone(tester));
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          return tester.getRect(find.byKey(const ValueKey('app-view-toolbar')));
        }

        // 400 logical pixels wide: the toolbar does not fit between the sides, and is put
        // to the right of the buttons.
        final narrow = await reveal(2);
        expect(narrow.left, greaterThanOrEqualTo(plateRight));
        expect(narrow.right, lessThanOrEqualTo(400 - 12 + 0.5));
        // 800 logical pixels wide, where the buttons are twice as large as the points are:
        // it is in the middle.
        final wide = await reveal(1);
        expect(wide.center.dx, closeTo(400, 1));
      },
    );

    seamlessTest('the toolbar takes the pointer over what is under it', (
      tester,
    ) async {
      final rig = await open(tester);
      final mouse = await _mouse(tester, const Offset(60, 200));
      await mouse.moveTo(zone(tester));
      await tester.pump(const Duration(seconds: 1));
      expect(out(tester), isTrue);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('app-view-end')));
      await settle(tester);
      expect(rig.session.ended, 1);
      expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
    });
  });
}
