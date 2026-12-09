// Renders reference images of the window buttons that are drawn over the picture of a window
// of a remote app, and of the toolbar coming out of such a window, on a light and a dark title
// bar: the buttons while the window is in use, while it is not, and with the pointer over them;
// a close-up of the corner, with the sharing badge of the other computer's system as it is when
// the buttons are not drawn, and as it is when they are; and the toolbar after the pointer has
// rested in the middle of the title bar. It only runs when KD_SHOT_DIR names a folder to write
// them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
//
// The sharing badge is drawn into the pictures by [BadgeMac], as a grey pill over the window
// buttons of the picture; everything else inside the window is the real view.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_view_toolbar.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';

import '../features/session/app_windows/_seamless_harness.dart' show SeamlessRig, settle, window;
import '../features/session/app_windows/_sharing_badge.dart';
import '_shot_support.dart';

const _variants = [('light', Brightness.light), ('dark', Brightness.dark)];

/// The window, in logical pixels (a point of the other computer is one, and the screen has
/// two pixels to each).
const _size = Size(560, 340);

const _buttonsAt = Rect.fromLTWH(8, 9, 52, 12);
const _titleBarAt = Rect.fromLTWH(0, 0, 560, 30);

/// The pointer, drawn where it rests.
class _Pointer extends StatelessWidget {
  const _Pointer();

  @override
  Widget build(BuildContext context) => CustomPaint(size: const Size(18, 24), painter: _Arrow());
}

class _Arrow extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 17)
      ..lineTo(4.5, 13)
      ..lineTo(7.5, 20)
      ..lineTo(10.5, 18.6)
      ..lineTo(7.6, 12)
      ..lineTo(13, 12)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Arrow old) => false;
}

Future<SeamlessRig> _scene(
  WidgetTester tester, {
  required Brightness brightness,
  bool withButtons = true,
  bool active = true,
  Widget? over,
}) async {
  final dark = brightness == Brightness.dark;
  final session = BadgeMac(
    appView: MockAppViewOptions(
      initialWindows: const [],
      windowFontFamily: 'KdShot',
      windowsDark: dark,
    ),
    dark: dark,
  );
  final rig = SeamlessRig.create(session: session);
  await rig.open(tester);
  await rig.list(tester, [
    window(
      1,
      title: 'Untitled',
      width: (_size.width * 2).round(),
      height: (_size.height * 2).round(),
      active: active,
      titleBar: withButtons ? _titleBarAt : null,
      buttons: withButtons ? _buttonsAt : null,
    ),
  ]);
  shotSize(tester, _size);
  final w = rig.windows.windowById(1)!;
  await tester.pumpWidget(
    shotApp(
      Stack(
        children: [
          Positioned.fill(
            child: AppWindowView(windows: rig.windows, window: w),
          ),
          ?over,
        ],
      ),
      brightness: brightness,
      locale: const Locale('en'),
    ),
  );
  await settle(tester);
  if (active) {
    rig.host.activatedBy(rig.view(1));
    await settle(tester);
  }
  return rig;
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

/// Where the corner of the window is, in the pixels of the screen, for the close-ups.
const _corner = Rect.fromLTWH(0, 0, 200, 76);

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, brightness) in _variants) {
    testWidgets('the buttons while the window is in use, $tag', (tester) async {
      await _scene(tester, brightness: brightness);
      await saveShot(tester, 'buttons-$tag-active');
      await saveCrop(tester, 'buttons-$tag-active-closeup', _corner);
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the buttons while the window is not in use, $tag', (tester) async {
      await _scene(tester, brightness: brightness, active: false);
      await saveShot(tester, 'buttons-$tag-inactive');
      await saveCrop(tester, 'buttons-$tag-inactive-closeup', _corner);
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the buttons with the pointer over them, $tag', (tester) async {
      await _scene(tester, brightness: brightness);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(300, 200));
      addTearDown(mouse.removePointer);
      await tester.pump();
      await mouse.moveTo(const Offset(34, 15));
      await tester.pump();
      await saveShot(tester, 'buttons-$tag-hover');
      await saveCrop(tester, 'buttons-$tag-hover-closeup', _corner);
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the same corner with the badge showing, $tag', (tester) async {
      // No place for the buttons: nothing is drawn over the badge.
      await _scene(tester, brightness: brightness, withButtons: false);
      await saveShot(tester, 'badge-$tag-uncovered');
      await saveCrop(tester, 'badge-$tag-uncovered-closeup', _corner);
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar after the pointer rested in the middle of the title bar, $tag', (
      tester,
    ) async {
      final rig = await _scene(
        tester,
        brightness: brightness,
        // The pointer, where it rests: the middle of the strip.
        over: const Positioned(left: 280, top: 12, child: IgnorePointer(child: _Pointer())),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100, 200));
      addTearDown(mouse.removePointer);
      await tester.pump();
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone'))) + const Offset(0, -4),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, 'toolbar-$tag-out');
      expect(rig.windows.windowById(1), isNotNull);
      await _end(tester);
    }, skip: !canShoot);
  }

  testWidgets('where the strip is, against the frame Windows puts over the top', (tester) async {
    // The first eight pixels belong to the frame the window is resized by; the strip is below.
    await _scene(
      tester,
      brightness: Brightness.light,
      over: const Positioned.fill(child: IgnorePointer(child: _Map())),
    );
    await saveShot(tester, 'toolbar-zone-map');
    await saveCrop(
      tester,
      'toolbar-zone-map-closeup',
      const Rect.fromLTWH(0, 0, 1120, 90),
      scale: 1,
    );
    await _end(tester);
  }, skip: !canShoot);
}

/// The frame over the top of the window, and the strip, marked.
class _Map extends StatelessWidget {
  const _Map();

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: 8,
        child: ColoredBox(
          color: const Color(0x66E5484D),
          child: _label(' frame that resizes the window: 8 px'),
        ),
      ),
      Positioned(
        top: kAppWindowEdgeGuard,
        left: (_size.width - kAppWindowRevealZone.width) / 2,
        width: kAppWindowRevealZone.width,
        height: kAppWindowRevealZone.height,
        child: ColoredBox(
          color: const Color(0x663B82F6),
          child: _label(' strip: rest the pointer here'),
        ),
      ),
    ],
  );

  Widget _label(String text) => Align(
    alignment: Alignment.centerLeft,
    child: Text(
      text,
      style: const TextStyle(fontSize: 8, color: Colors.black, fontFamily: 'KdShot', height: 1),
    ),
  );
}
