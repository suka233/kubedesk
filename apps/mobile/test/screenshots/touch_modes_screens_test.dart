// Renders reference images of the touch modes on a phone with the mock session: the touchpad mode with
// its cursor and scroll bar, the bar lit by a finger, the magnifier of a long press, the cursor speed
// in the settings, the gesture help and the first hint; and the direct mode with its first hint, its
// scroll bar, the picture moved by one finger and the rings of a tap, two taps and a long press; and the
// scroll stick of the toolbar at rest and held. It
// only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese
// glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/harness.dart';

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// Where a finger is, drawn over the page so that the images show the hand's place.
final _finger = ValueNotifier<Offset?>(null);

Duration ms(int v) => Duration(milliseconds: v);

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  // Pictures are decoded off the frame loop; give them a moment, then draw again.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shot/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// A grey disc the size of a fingertip pad, over the page.
class _FingerMarker extends StatelessWidget {
  const _FingerMarker();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<Offset?>(
      valueListenable: _finger,
      builder: (context, at, _) => at == null
          ? const SizedBox.shrink()
          : Stack(
              children: [
                Positioned(
                  left: at.dx - 26,
                  top: at.dy - 26,
                  width: 52,
                  height: 52,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0x55808890),
                      border: Border.all(color: const Color(0x99FFFFFF), width: 2),
                    ),
                  ),
                ),
              ],
            ),
    ),
  );
}

/// Buttons take their text style without a font family, which in a test is a font with no
/// letters in it at all; give them the one that was loaded.
class _ButtonFonts extends StatelessWidget {
  const _ButtonFonts({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    ButtonStyle? withFont(ButtonStyle? style) => style?.copyWith(
      textStyle: WidgetStatePropertyAll(theme.textTheme.labelLarge!.copyWith(fontFamily: 'Roboto')),
    );
    return Theme(
      data: theme.copyWith(
        textButtonTheme: TextButtonThemeData(style: withFont(theme.textButtonTheme.style)),
        filledButtonTheme: FilledButtonThemeData(style: withFont(theme.filledButtonTheme.style)),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: withFont(theme.outlinedButtonTheme.style),
        ),
      ),
      child: child,
    );
  }
}

void main() {
  final canShoot = _shot != null && File(_fontPath).existsSync();

  setUpAll(() async {
    if (!canShoot) return;
    final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
    // The app theme asks for the platform fonts; lend them a font that has
    // Chinese glyphs so the text in the image can be read.
    for (final family in [
      'Roboto',
      'FlutterTest',
      '.AppleSystemUIFont',
      '.SF UI Text',
      '.SF Pro Text',
      'Menlo',
      'SF Mono',
      'Roboto Mono',
    ]) {
      final font = FontLoader(family)..addFont(Future.value(bytes));
      await font.load();
    }
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  setUp(() {
    _finger.value = null;
  });

  /// A session on a 390 x 844 phone in the touchpad mode (or [mode]). With [hint] the first
  /// hint of the mode stays on screen.
  Future<MockRemoteSession> start(
    WidgetTester tester, {
    required LanguageSetting language,
    required ThemeSetting theme,
    bool hint = false,
    TouchMode mode = TouchMode.touchpad,
  }) async {
    final prefs = MobilePrefs();
    await prefs.setTouchMode(mode);
    if (hint) {
      resetSessionCoach();
    } else {
      skipSessionCoach();
    }
    final session = MockRemoteSession(
      options: const MockOptions.test(platform: DevicePlatform.android),
      sessionId: 's1',
      peerId: 'office-pc',
      peerName: 'Office PC',
    );
    await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      prefs: prefs,
      settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
      devicePixelRatio: 2,
      size: const Size(390, 844),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: KdApp(
          home: _ButtonFonts(
            child: Stack(
              fit: StackFit.expand,
              children: [
                SessionPage(session: session),
                const _FingerMarker(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  /// Lets an animation that started now run its course (the first frame only starts its clock).
  Future<void> animate(WidgetTester tester, [int millis = 300]) async {
    await tester.pump();
    await tester.pump(ms(millis));
  }

  /// Puts the cursor on a remote point (the mock desktop is 1920 x 1080).
  void cursorAt(WidgetTester tester, Offset remote) {
    tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine.resetCursor(remote);
  }

  /// A stroke of one finger that starts and ends away from anything, to hand the cursor to the
  /// phone: the follow of the other computer's pointer is for later.
  Future<void> pinchOut(WidgetTester tester, Offset centre) async {
    final a = await tester.startGesture(centre - const Offset(30, 0), pointer: 11);
    final b = await tester.startGesture(centre + const Offset(30, 0), pointer: 12);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-9, 0));
      await b.moveBy(const Offset(9, 0));
    }
    await a.up();
    await b.up();
    await tester.pump();
  }

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    testWidgets('session with cursor and scroll bar $look', (tester) async {
      await start(tester, language: language, theme: theme);
      // The cursor over the title bar of the picture's first window.
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      await _save(tester, 'session-default-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('scroll bar touched $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      final track = tester.getRect(find.byKey(const ValueKey('scroll-track')));
      final at = Offset(track.center.dx, track.center.dy + 40);
      final g = await tester.startGesture(at + const Offset(0, -40));
      _finger.value = at + const Offset(-14, 0);
      await g.moveBy(const Offset(0, 20));
      await g.moveBy(const Offset(0, 20));
      await animate(tester);
      await _save(tester, 'scrollbar-active-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('arrow held $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      final arrow = tester.getCenter(find.byKey(const ValueKey('scroll-arrow-down')));
      final g = await tester.startGesture(arrow);
      _finger.value = arrow + const Offset(-30, 0);
      await animate(tester, 700);
      await _save(tester, 'scrollbar-arrow-held-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('magnifier of a long press $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      // The finger rests below the picture, away from the cursor it controls.
      const at = Offset(120, 560);
      final g = await tester.startGesture(at);
      _finger.value = at;
      await tester.pump(ms(600));
      await animate(tester);
      await _save(tester, 'magnifier-armed-$look');
      await g.moveBy(const Offset(16, -10));
      await g.moveBy(const Offset(14, -8));
      await animate(tester);
      _finger.value = at + const Offset(30, -18);
      await _save(tester, 'magnifier-dragging-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('picture moved and zoomed $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(1500, 420));
      await tester.pump();
      await pinchOut(tester, const Offset(180, 430));
      // Two fingers pull the picture to the right, so far that it leaves the cursor at the edge
      // of the screen.
      final a = await tester.startGesture(const Offset(100, 650), pointer: 21);
      final b = await tester.startGesture(const Offset(160, 650), pointer: 22);
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(-12, 0));
        await b.moveBy(const Offset(-12, 0));
      }
      _finger.value = const Offset(100, 650);
      await tester.pump(ms(250));
      await _save(tester, 'picture-moved-$look');
      await a.up();
      await b.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('gesture help $look', (tester) async {
      await start(tester, language: language, theme: theme);
      await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
      await tester.pumpAndSettle();
      final help = find.text(language == LanguageSetting.zh ? '触控手势' : 'Touch gestures');
      await tester.dragUntilVisible(help, find.byType(ListView).first, const Offset(0, -120));
      await tester.drag(find.byType(ListView).first, const Offset(0, 160));
      await tester.pumpAndSettle();
      await tester.tap(help);
      await tester.pumpAndSettle();
      await _save(tester, 'gesture-help-$look');
      await tester.drag(find.byType(ListView).first, const Offset(0, -520));
      await tester.pumpAndSettle();
      await _save(tester, 'gesture-help-more-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('first hint $look', (tester) async {
      await start(tester, language: language, theme: theme, hint: true);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      await _save(tester, 'first-hint-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('first hint of the direct mode $look', (tester) async {
      await start(tester, language: language, theme: theme, hint: true, mode: TouchMode.direct);
      await _save(tester, 'direct-first-hint-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('direct mode: the scroll bar touched $look', (tester) async {
      await start(tester, language: language, theme: theme, mode: TouchMode.direct);
      await _save(tester, 'direct-session-$look');
      final track = tester.getRect(find.byKey(const ValueKey('scroll-track')));
      final at = Offset(track.center.dx, track.center.dy + 40);
      final g = await tester.startGesture(at + const Offset(0, -40));
      _finger.value = at + const Offset(-14, 0);
      await g.moveBy(const Offset(0, 20));
      await g.moveBy(const Offset(0, 20));
      await animate(tester);
      await _save(tester, 'direct-scrollbar-active-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('direct mode: the picture moved by one finger $look', (tester) async {
      await start(tester, language: language, theme: theme, mode: TouchMode.direct);
      await pinchOut(tester, const Offset(180, 430));
      const from = Offset(250, 600);
      final g = await tester.startGesture(from);
      _finger.value = from;
      await g.moveBy(const Offset(-40, -30));
      await g.moveBy(const Offset(-40, -30));
      await g.moveBy(const Offset(-40, -30));
      _finger.value = from + const Offset(-120, -90);
      await tester.pump(ms(100));
      await _save(tester, 'direct-pan-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('direct mode: the ring of a tap $look', (tester) async {
      await start(tester, language: language, theme: theme, mode: TouchMode.direct);
      const at = Offset(106, 379);
      final g = await tester.startGesture(at);
      _finger.value = at;
      await tester.pump(ms(60));
      await g.up();
      // The finger is off the glass when the click goes out: the ring is all there is.
      _finger.value = null;
      await tester.pump(ms(100));
      await _save(tester, 'direct-tap-$look');
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('direct mode: the rings of two taps $look', (tester) async {
      await start(tester, language: language, theme: theme, mode: TouchMode.direct);
      const at = Offset(106, 379);
      for (var i = 0; i < 2; i++) {
        final g = await tester.startGesture(at);
        await tester.pump(ms(50));
        await g.up();
        if (i == 0) await tester.pump(ms(110));
      }
      await tester.pump(ms(110));
      await _save(tester, 'direct-double-tap-$look');
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('direct mode: the ring of a long press $look', (tester) async {
      await start(tester, language: language, theme: theme, mode: TouchMode.direct);
      const at = Offset(106, 379);
      final g = await tester.startGesture(at);
      _finger.value = at;
      await tester.pump(ms(560));
      await tester.pump(ms(120));
      await _save(tester, 'direct-long-press-$look');
      await g.up();
      _finger.value = null;
      await tester.pump(ms(1500));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('scroll stick at rest and tapped $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      await _save(tester, 'stick-rest-$look');
      await tester.tap(find.byKey(const ValueKey('toolbar-scroll-stick')));
      await tester.pump(ms(300));
      await _save(tester, 'stick-hint-$look');
      await tester.pump(ms(4000));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('scroll stick held and slid $look', (tester) async {
      await start(tester, language: language, theme: theme);
      cursorAt(tester, const Offset(520, 330));
      await tester.pump();
      final at = tester.getCenter(find.byKey(const ValueKey('toolbar-scroll-stick')));
      Future<void> hold(String name, Offset move) async {
        final g = await tester.startGesture(at);
        await tester.pump(ms(200));
        if (move != Offset.zero) {
          await g.moveBy(move);
          await tester.pump(ms(250));
        }
        await _save(tester, 'stick-$name-$look');
        // A touch that did not slide and was lifted would only say how it is used.
        await g.cancel();
        await tester.pump(ms(400));
      }

      await hold('pressed', Offset.zero);
      await hold('slight-up', const Offset(0, -14));
      await hold('up', const Offset(0, -34));
      await hold('down', const Offset(0, 30));
      await hold('left', const Offset(-34, 0));
      await hold('down-right', const Offset(24, 24));
      await hold('rim', const Offset(0, -80));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('touch mode picker with the gesture guide $look', (tester) async {
      await start(tester, language: language, theme: theme);
      await tester.tap(find.byIcon(Icons.touch_app_outlined).first);
      await tester.pumpAndSettle();
      await _save(tester, 'mode-picker-guide-$look');
      await tester.tap(find.byKey(const ValueKey('touch-mode-guide')));
      await tester.pumpAndSettle();
      await _save(tester, 'gesture-guide-from-picker-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(1500));
    }, skip: !canShoot);

    testWidgets('settings: cursor speed $look', (tester) async {
      final prefs = MobilePrefs();
      await pumpMobileApp(
        tester,
        const SizedBox.shrink(),
        prefs: prefs,
        settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
        devicePixelRatio: 2,
        size: const Size(390, 844),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: _boundary,
          child: const KdApp(home: _ButtonFonts(child: SettingsPage())),
        ),
      );
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('settings-pointer-speed'));
      await tester.dragUntilVisible(slider, find.byType(Scrollable).first, const Offset(0, -120));
      // Back a little, so that the blocks round it show too.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 300));
      await tester.pumpAndSettle();
      await tester.drag(slider, const Offset(40, 0));
      await tester.pumpAndSettle();
      await _save(tester, 'settings-cursor-speed-$look');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(ms(500));
    }, skip: !canShoot);
  }
}
