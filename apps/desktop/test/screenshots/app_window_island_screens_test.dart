// Renders reference images of the island at the top of the window of a remote app, over the
// picture of a light app and of a dark one (drawn here, as a stand-in for the other computer's
// window): collapsed while the window is in front, behind another, being resized and paused;
// out, with the pointer on it; with its menu open, and the quality submenu; docked to the
// left and to the right; in a narrow window; and in Chinese. In the bar style: every state over
// a light, a dark and a busy picture, at rest and with the pointer near, out, and with what it
// says when the pointer rests on it. It only runs when KD_SHOT_DIR
// names a folder to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT,
// default: a macOS one).
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart' show QualityPreset;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';

import '_shot_support.dart';

const _wide = Size(640, 470);
const _narrow = Size(264, 470);

/// The app the window is of, in its light and its dark clothes.
class _Look {
  const _Look({
    required this.name,
    required this.brightness,
    required this.bar,
    required this.body,
    required this.side,
    required this.ink,
    required this.faint,
    required this.line,
    required this.field,
  });

  final String name;
  final Brightness brightness;
  final Color bar;
  final Color body;
  final Color side;
  final Color ink;
  final Color faint;
  final Color line;
  final Color field;
}

const _light = _Look(
  name: 'light',
  brightness: Brightness.light,
  bar: Color(0xFFF1F1F3),
  body: Color(0xFFFFFFFF),
  side: Color(0xFFF6F6F8),
  ink: Color(0xFF1D1D1F),
  faint: Color(0xFF8E8E93),
  line: Color(0xFFE3E3E6),
  field: Color(0xFFE4E4E8),
);

const _dark = _Look(
  name: 'dark',
  brightness: Brightness.dark,
  bar: Color(0xFF2B2B2E),
  body: Color(0xFF1E1E1F),
  side: Color(0xFF252527),
  ink: Color(0xFFE9E9EC),
  faint: Color(0xFF8E8E93),
  line: Color(0xFF38383B),
  field: Color(0xFF3A3A3D),
);

/// A window of a Mac app as its picture shows it: the buttons at the top-left, a title bar
/// with a toolbar in it, a sidebar and a page. The island goes over it.
class _FakeApp extends StatelessWidget {
  const _FakeApp({required this.look, required this.wide});

  final _Look look;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    TextStyle style(double size, Color color, {FontWeight? weight}) => TextStyle(
      fontFamily: 'KdShot',
      fontSize: size,
      color: color,
      fontWeight: weight,
      height: 1.25,
    );
    Widget bar(double width, {double height = 8, Color? color}) => Container(
      width: width,
      height: height,
      margin: const EdgeInsets.only(bottom: 11),
      decoration: BoxDecoration(
        color: color ?? look.line,
        borderRadius: BorderRadius.circular(4),
      ),
    );
    Widget light(Color c) => Container(
      width: 12,
      height: 12,
      margin: const EdgeInsets.only(right: 8),
      decoration: BoxDecoration(color: c, shape: BoxShape.circle),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: look.body,
        child: Column(
          children: [
            Container(
              height: 52,
              color: look.bar,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  light(const Color(0xFFFF5F57)),
                  light(const Color(0xFFFEBC2E)),
                  light(const Color(0xFF28C840)),
                  const SizedBox(width: 14),
                  Icon(Icons.view_sidebar_outlined, size: 18, color: look.faint),
                  const Spacer(),
                  if (wide) ...[
                    Text('Notes', style: style(13, look.ink, weight: FontWeight.w600)),
                    const Spacer(),
                    Icon(Icons.ios_share_rounded, size: 18, color: look.faint),
                    const SizedBox(width: 12),
                    Container(
                      width: 96,
                      height: 24,
                      decoration: BoxDecoration(
                        color: look.field,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.only(left: 8),
                      child: Text('Search', style: style(11, look.faint)),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: look.line),
            Expanded(
              child: Row(
                children: [
                  if (wide)
                    Container(
                      width: 168,
                      color: look.side,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Folders', style: style(11, look.faint, weight: FontWeight.w600)),
                          const SizedBox(height: 10),
                          for (final (i, name) in [
                            'All notes',
                            'Work',
                            'Recipes',
                            'Travel',
                          ].indexed)
                            Container(
                              height: 26,
                              margin: const EdgeInsets.only(bottom: 3),
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              alignment: Alignment.centerLeft,
                              decoration: BoxDecoration(
                                color: i == 1 ? const Color(0xFFE5B63D) : null,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                name,
                                style: style(12, i == 1 ? Colors.black : look.ink),
                              ),
                            ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(22, 18, 22, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Weekly plan', style: style(20, look.ink, weight: FontWeight.w700)),
                          const SizedBox(height: 14),
                          bar(300),
                          bar(360),
                          bar(250),
                          bar(330),
                          bar(200),
                          const SizedBox(height: 6),
                          bar(340),
                          bar(280),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The pointer, drawn where it rests.
class _Arrow extends StatelessWidget {
  const _Arrow();

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(18, 24), painter: _ArrowPainter());
}

class _ArrowPainter extends CustomPainter {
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
    canvas.drawPath(path, Paint()..color = Colors.white);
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
  bool shouldRepaint(_ArrowPainter old) => false;
}

/// What the island is shown with.
class _Setup {
  const _Setup({
    this.look = _light,
    this.size = _wide,
    this.locale = const Locale('en'),
    this.presence = AppWindowPresence.foreground,
    this.fps,
    this.sizing = false,
    this.paused = false,
    this.dock = AppIslandDock.center,
    this.canQuit = true,
    this.maximized = false,
    this.pointer,
    this.style = AppIslandStyle.capsule,
    this.hoverExpand = true,
    this.link = AppIslandLink.good,
  });

  final _Look look;
  final Size size;
  final Locale locale;
  final AppWindowPresence presence;
  final double? fps;
  final bool sizing;
  final bool paused;
  final AppIslandDock dock;
  final bool canQuit;
  final bool maximized;

  /// Where to draw the pointer, if it is to be drawn.
  final Offset? pointer;
  final AppIslandStyle style;
  final bool hoverExpand;
  final AppIslandLink link;
}

Future<void> _scene(WidgetTester tester, _Setup s) async {
  shotSize(tester, s.size);
  await tester.pumpWidget(
    shotApp(
      Stack(
        fit: StackFit.expand,
        children: [
          _FakeApp(look: s.look, wide: s.size.width > 400),
          AppWindowIsland(
            presence: s.presence,
            framesPerSecond: s.fps,
            sizing: s.sizing,
            paused: s.paused,
            link: s.link,
            maximized: s.maximized,
            style: s.style,
            hoverExpand: s.hoverExpand,
            dock: s.dock,
            canQuit: s.canQuit,
            appName: s.locale.languageCode == 'zh' ? '备忘录' : 'Notes',
            deviceName: s.locale.languageCode == 'zh' ? '办公室的 Mac' : 'Office Mac',
            connectionDetail: s.locale.languageCode == 'zh' ? '直连 · 12 毫秒' : 'Direct · 12 ms',
            keyMapping: true,
            quality: QualityPreset.auto,
            onDragStart: () {},
            onMinimize: () {},
            onToggleMaximize: () {},
            onClose: () {},
            onQuit: () {},
            onCloseAll: () {},
            onRefresh: () {},
            onFullDesktop: () {},
            onToggleFullscreen: () {},
            onKeyMappingChanged: (_) {},
            onQualityChanged: (_) {},
            onStyleChanged: (_) {},
            onDockChanged: (_) {},
          ),
          if (s.pointer case final at?)
            Positioned(
              left: at.dx,
              top: at.dy,
              child: const IgnorePointer(child: _Arrow()),
            ),
        ],
      ),
      brightness: s.look.brightness,
      locale: s.locale,
    ),
  );
  await tester.pump();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<TestGesture> _mouseAt(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(2, 370));
  addTearDown(mouse.removePointer);
  await tester.pump();
  await mouse.moveTo(at);
  return mouse;
}

const _id = ValueKey('app-window-island');

Future<TestGesture> _out(WidgetTester tester) async {
  final mouse = await _mouseAt(tester, tester.getCenter(find.byKey(_id)));
  await tester.pump(kAppIslandHoverDelay + const Duration(milliseconds: 20));
  await _settle(tester);
  // Resting on the capsule that has come out.
  await mouse.moveTo(tester.getTopLeft(find.byKey(_id)) + const Offset(16, 19));
  await tester.pump();
  return mouse;
}

Future<void> _menu(WidgetTester tester) async {
  await _out(tester);
  await tester.tap(find.byKey(const ValueKey('app-island-more')));
  await _settle(tester);
}

/// A picture with much going on in it, light and dark next to each other.
class _Busy extends CustomPainter {
  const _Busy();

  @override
  void paint(Canvas canvas, Size size) {
    const colors = [
      Color(0xFFE8574A),
      Color(0xFFF7D154),
      Color(0xFF3AA76D),
      Color(0xFFF4F1EA),
      Color(0xFF2B5FAB),
      Color(0xFF1C1B22),
      Color(0xFFE98BB4),
    ];
    var i = 0;
    for (var x = -size.height; x < size.width; x += 11) {
      final path = Path()
        ..moveTo(x, size.height)
        ..lineTo(x + size.height, 0)
        ..lineTo(x + size.height + 11, 0)
        ..lineTo(x + 11, size.height)
        ..close();
      canvas.drawPath(path, Paint()..color = colors[i++ * 3 % colors.length]);
    }
  }

  @override
  bool shouldRepaint(_Busy old) => false;
}

/// What the island can have to say, and what it is called in the picture.
const _states = <(String, AppWindowPresence, AppIslandLink, AppIslandPicture, bool, bool)>[
  (
    'In front',
    AppWindowPresence.foreground,
    AppIslandLink.good,
    AppIslandPicture.ready,
    false,
    false,
  ),
  (
    'Background',
    AppWindowPresence.background,
    AppIslandLink.good,
    AppIslandPicture.ready,
    false,
    false,
  ),
  ('Hidden', AppWindowPresence.hidden, AppIslandLink.good, AppIslandPicture.ready, false, false),
  ('Paused', AppWindowPresence.foreground, AppIslandLink.good, AppIslandPicture.ready, true, false),
  (
    'Poor connection',
    AppWindowPresence.foreground,
    AppIslandLink.poor,
    AppIslandPicture.ready,
    false,
    false,
  ),
  (
    'Reconnecting',
    AppWindowPresence.foreground,
    AppIslandLink.reconnecting,
    AppIslandPicture.ready,
    false,
    false,
  ),
  (
    'Waiting, resizing',
    AppWindowPresence.foreground,
    AppIslandLink.good,
    AppIslandPicture.waiting,
    false,
    false,
  ),
  (
    'No picture',
    AppWindowPresence.foreground,
    AppIslandLink.good,
    AppIslandPicture.failed,
    false,
    false,
  ),
  (
    'Disconnected',
    AppWindowPresence.foreground,
    AppIslandLink.lost,
    AppIslandPicture.ready,
    false,
    false,
  ),
];

/// Every state, a row each, over each of the pictures: first at rest, then with the pointer
/// near (a press that is held, which does not bring the island out).
Future<void> _sheet(WidgetTester tester, AppIslandStyle style, {required bool near}) async {
  const cell = Size(210, 40);
  shotSize(tester, Size(130 + cell.width * 4, cell.height * _states.length));
  Widget over(Widget picture, Widget island) => SizedBox.fromSize(
    size: cell,
    child: Stack(fit: StackFit.expand, children: [picture, island]),
  );
  await tester.pumpWidget(
    shotApp(
      Column(
        children: [
          for (final (name, presence, link, picture, paused, sizing) in _states)
            Row(
              children: [
                SizedBox(
                  width: 130,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(name, style: const TextStyle(fontFamily: 'KdShot', fontSize: 12)),
                  ),
                ),
                for (final under in const [
                  ColoredBox(color: Color(0xFFF6F6F8)),
                  ColoredBox(color: Color(0xFF1E1E1F)),
                  ColoredBox(color: Color(0xFF808488)),
                  CustomPaint(painter: _Busy()),
                ])
                  over(
                    under,
                    AppWindowIsland(
                      presence: presence,
                      link: link,
                      picture: picture,
                      paused: paused,
                      sizing: sizing,
                      style: style,
                      clearLeft: 0,
                      appName: 'Notes',
                      onDragStart: () {},
                      onMinimize: () {},
                      onToggleMaximize: () {},
                      onClose: () {},
                    ),
                  ),
              ],
            ),
        ],
      ),
      brightness: Brightness.light,
      locale: const Locale('en'),
    ),
  );
  await tester.pump(const Duration(milliseconds: 20));
  if (near) {
    final islands = find.byKey(_id);
    for (var i = 0; i < islands.evaluate().length; i++) {
      final press = await tester.startGesture(
        tester.getCenter(islands.at(i)),
        pointer: 100 + i,
        kind: PointerDeviceKind.mouse,
      );
      addTearDown(press.cancel);
    }
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
}

void main() {
  setUpAll(loadShotFonts);

  for (final style in AppIslandStyle.values) {
    testWidgets('every state of the ${style.name}', (tester) async {
      await _sheet(tester, style, near: false);
      await saveShot(tester, 'island-states-${style.name}');
      await _end(tester);
    }, skip: !canShoot);
  }

  testWidgets('every state of the bar with the pointer near', (tester) async {
    await _sheet(tester, AppIslandStyle.bar, near: true);
    await saveShot(tester, 'island-states-bar-near');
    await _end(tester);
  }, skip: !canShoot);

  for (final look in [_light, _dark]) {
    final n = look.name;
    const bar = AppIslandStyle.bar;

    testWidgets('bar, in a window, $n', (tester) async {
      await _scene(tester, _Setup(look: look, style: bar));
      await saveShot(tester, 'bar-collapsed-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('a poor connection, in both styles, in Chinese, $n', (tester) async {
      for (final style in AppIslandStyle.values) {
        await _scene(
          tester,
          _Setup(look: look, style: style, link: AppIslandLink.poor, locale: const Locale('zh')),
        );
        await saveShot(tester, '${style.name}-poor-zh-$n');
        await _end(tester);
      }
    }, skip: !canShoot);

    testWidgets('bar, out, and on its way there, $n', (tester) async {
      await _scene(tester, _Setup(look: look, style: bar));
      final mouse = await _mouseAt(tester, tester.getCenter(find.byKey(_id)));
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await saveShot(tester, 'bar-near-$n');
      await tester.pump(kAppIslandHoverDelay);
      for (final at in [40, 80, 120]) {
        await tester.pump(const Duration(milliseconds: 40));
        await saveShot(tester, 'bar-opening-$at-$n');
      }
      await _settle(tester);
      await saveShot(tester, 'bar-expanded-$n');
      await mouse.moveTo(const Offset(2, 370));
      await _end(tester);
    }, skip: !canShoot);

    for (final zh in [false, true]) {
      final locale = Locale(zh ? 'zh' : 'en');
      for (final style in AppIslandStyle.values) {
        testWidgets('what the ${style.name} says on hover, $n $locale', (tester) async {
          await _scene(
            tester,
            _Setup(look: look, style: style, hoverExpand: false, locale: locale),
          );
          await _mouseAt(tester, tester.getCenter(find.byKey(_id)));
          await _settle(tester);
          await _settle(tester);
          await saveShot(tester, '${style.name}-hint-$n-$locale');
          await _end(tester);
        }, skip: !canShoot);
      }
    }

    testWidgets('the style entries of the menu, $n', (tester) async {
      await _scene(tester, _Setup(look: look, style: bar, locale: const Locale('zh')));
      await _menu(tester);
      await tester.tap(find.byKey(const ValueKey('app-island-style')));
      await _settle(tester);
      await saveShot(tester, 'bar-menu-style-$n');
      await _end(tester);
    }, skip: !canShoot);
  }

  for (final look in [_light, _dark]) {
    final n = look.name;

    testWidgets('collapsed, in front, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      await saveShot(tester, 'island-collapsed-foreground-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('collapsed, behind another window, $n', (tester) async {
      await _scene(tester, _Setup(look: look, presence: AppWindowPresence.background, fps: 15));
      await saveShot(tester, 'island-collapsed-background-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('collapsed, waiting for the other computer to lay the window out, $n', (
      tester,
    ) async {
      await _scene(tester, _Setup(look: look, sizing: true));
      await tester.pump(const Duration(milliseconds: 250));
      await saveShot(tester, 'island-collapsed-sizing-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('collapsed, paused, $n', (tester) async {
      await _scene(tester, _Setup(look: look, paused: true));
      await saveShot(tester, 'island-collapsed-paused-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('out, with the pointer on it, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      await _out(tester);
      final at = tester.getTopLeft(find.byKey(_id)) + const Offset(40, 19);
      await _scene(tester, _Setup(look: look, fps: 60, pointer: at + const Offset(-6, -4)));
      await _settle(tester);
      await saveShot(tester, 'island-expanded-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('out, the pointer on the close button and on the other buttons, $n', (
      tester,
    ) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      final mouse = await _out(tester);
      final close = tester.getCenter(find.byKey(const ValueKey('app-island-close')));
      final more = tester.getCenter(find.byKey(const ValueKey('app-island-more')));
      await mouse.moveTo(close);
      await tester.pump();
      await saveShot(tester, 'island-expanded-hover-close-$n');
      await mouse.moveTo(more);
      await tester.pump(const Duration(milliseconds: 200));
      await saveShot(tester, 'island-expanded-hover-more-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('out, window maximized, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 58, maximized: true));
      await _out(tester);
      await saveShot(tester, 'island-expanded-maximized-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('menu open, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      await _menu(tester);
      await saveShot(tester, 'island-menu-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('menu open, the app cannot be quit, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60, canQuit: false));
      await _menu(tester);
      await saveShot(tester, 'island-menu-no-quit-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('menu open, the quality entries, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      await _menu(tester);
      await tester.tap(find.byKey(const ValueKey('app-island-quality')));
      await _settle(tester);
      await saveShot(tester, 'island-menu-quality-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('menu open, the island position entries, $n', (tester) async {
      await _scene(tester, _Setup(look: look, fps: 60));
      await _menu(tester);
      await tester.tap(find.byKey(const ValueKey('app-island-position')));
      await _settle(tester);
      await saveShot(tester, 'island-menu-position-$n');
      await _end(tester);
    }, skip: !canShoot);

    for (final dock in [AppIslandDock.left, AppIslandDock.right]) {
      final d = dock.name;
      testWidgets('docked $d, collapsed, $n', (tester) async {
        await _scene(tester, _Setup(look: look, dock: dock, fps: 60));
        await saveShot(tester, 'island-dock-$d-collapsed-$n');
        await _end(tester);
      }, skip: !canShoot);

      testWidgets('docked $d, out, $n', (tester) async {
        await _scene(tester, _Setup(look: look, dock: dock, fps: 60));
        await _out(tester);
        await saveShot(tester, 'island-dock-$d-expanded-$n');
        await _end(tester);
      }, skip: !canShoot);

      testWidgets('docked $d, menu open, $n', (tester) async {
        await _scene(tester, _Setup(look: look, dock: dock, fps: 60));
        await _menu(tester);
        await saveShot(tester, 'island-dock-$d-menu-$n');
        await _end(tester);
      }, skip: !canShoot);
    }

    testWidgets('narrow window, collapsed, out and with the menu, $n', (tester) async {
      await _scene(tester, _Setup(look: look, size: _narrow, fps: 60));
      await saveShot(tester, 'island-narrow-collapsed-$n');
      await _out(tester);
      await saveShot(tester, 'island-narrow-expanded-$n');
      await tester.tap(find.byKey(const ValueKey('app-island-more')));
      await _settle(tester);
      await saveShot(tester, 'island-narrow-menu-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('narrow window, docked right, menu open, $n', (tester) async {
      await _scene(
        tester,
        _Setup(look: look, size: _narrow, dock: AppIslandDock.right, fps: 60),
      );
      await _menu(tester);
      await saveShot(tester, 'island-narrow-dock-right-menu-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('narrow window, docked left, menu open, $n', (tester) async {
      await _scene(tester, _Setup(look: look, size: _narrow, dock: AppIslandDock.left, fps: 60));
      await _menu(tester);
      await saveShot(tester, 'island-narrow-dock-left-menu-$n');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('in Chinese, $n', (tester) async {
      const zh = Locale('zh');
      await _scene(tester, _Setup(look: look, locale: zh, fps: 60));
      await saveShot(tester, 'island-zh-collapsed-$n');
      await _end(tester);
      await _scene(
        tester,
        _Setup(look: look, locale: zh, presence: AppWindowPresence.background, fps: 15),
      );
      await saveShot(tester, 'island-zh-collapsed-background-$n');
      await _end(tester);
      await _scene(tester, _Setup(look: look, locale: zh, fps: 60));
      await _menu(tester);
      await saveShot(tester, 'island-zh-menu-$n');
      await _end(tester);
    }, skip: !canShoot);
  }
}
