import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import 'camera_math.dart';

part 'recorder_camera.dart';

/// Recording dimensions and timing, in logical pixels and simulated time.
class MediaSpec {
  const MediaSpec({
    required this.size,
    required this.pixelRatio,
    required this.fps,
    required this.duration,
    this.posterAt = Duration.zero,
    this.touch = false,
    this.fixedPointerSize = false,
  });

  final Size size;
  final double pixelRatio;
  final int fps;
  final Duration duration;
  final Duration posterAt;
  final bool touch;

  /// Draws the recorder's pointer, touch marks and click ripple at scene scale.
  final bool fixedPointerSize;

  int frameAt(Duration time) =>
      (time.inMicroseconds * fps + Duration.microsecondsPerSecond - 1) ~/
      Duration.microsecondsPerSecond;
}

/// Registers an offscreen recording that is skipped in a normal test run.
void mediaScene(
  String name,
  MediaSpec spec,
  Future<void> Function(MediaRecorder run) script,
) {
  final env = Platform.environment;
  final output = env['KD_MEDIA_DIR'];
  final requested = env['KD_MEDIA_SCENE'];
  testWidgets(
    name,
    (tester) async {
      final language = env['KD_MEDIA_LOCALE'] ?? 'zh';
      final theme = env['KD_MEDIA_THEME'] ?? 'light';
      if (!['zh', 'en'].contains(language) || !['light', 'dark'].contains(theme)) {
        throw ArgumentError('Use KD_MEDIA_LOCALE=zh|en and KD_MEDIA_THEME=light|dark.');
      }
      final run = MediaRecorder._(
        tester,
        spec,
        Directory('$output/$name'),
        locale: Locale(language),
        dark: theme == 'dark',
      );
      await run._prepare(env['KD_MEDIA_FONT']);
      try {
        await script(run);
        await run._finish();
      } finally {
        await run._dispose();
      }
    },
    skip: output == null || output.isEmpty || (requested != null && requested != name),
    timeout: const Timeout(Duration(minutes: 90)),
  );
}

/// Clock, pointer and widget actions for an offscreen scene script.
class MediaRecorder {
  MediaRecorder._(this.tester, this.spec, this._output, {required this.locale, required this.dark});

  static const _fontFamily = 'Media Demo Sans';
  static const _waveDuration = Duration(milliseconds: 420);

  final WidgetTester tester;
  final MediaSpec spec;
  final Locale locale;
  final bool dark;
  final Directory _output;
  final _boundary = GlobalKey();
  final _overlay = ValueNotifier<_PointerFrame>((
    position: null,
    click: null,
    wave: 1,
    fingers: [],
    arrow: true,
  ));

  MediaCamera? _camera;
  MockKubeDeskClient? _client;
  TestGesture? _mouse;
  Offset? _position;
  Offset? _click;
  List<Offset> _fingers = const [];
  Duration _clickedAt = Duration.zero;
  Duration _elapsed = Duration.zero;
  Duration _scriptTime = Duration.zero;
  int _frame = 0;

  /// Simulated time at the current frame.
  Duration get elapsed => _elapsed;

  /// Controls the crop of the recording without moving the widgets.
  MediaCamera get camera => _camera ??= MediaCamera._(this);

  /// Called before a frame is painted to refresh content driven by this clock.
  VoidCallback? beforeFrame;

  /// Paints over every frame after the camera, in logical pixels of the recording, so that
  /// words keep their size and place in a close-up. Needs [MediaSpec.fixedPointerSize].
  void Function(Canvas canvas, Size size)? foreground;

  /// Runs once the scene's widgets are gone, for timers that the scene's content left
  /// running: they have to run out before the test ends.
  Future<void> Function()? afterDispose;

  Future<void> _prepare(String? fontPath) async {
    if (fontPath == null || fontPath.isEmpty || !File(fontPath).existsSync()) {
      throw StateError('Set KD_MEDIA_FONT to a local Noto Sans SC TTF or OTF file.');
    }
    if (spec.fps <= 0 ||
        spec.duration <= Duration.zero ||
        spec.posterAt < Duration.zero ||
        spec.frameAt(spec.posterAt) >= spec.frameAt(spec.duration)) {
      throw ArgumentError('Use positive FPS and duration, with a poster inside the recording.');
    }
    tester.view
      ..devicePixelRatio = spec.pixelRatio
      ..physicalSize = spec.size * spec.pixelRatio;
    addTearDown(tester.view.reset);
    // The test binding draws every shadow as a hard solid shape; the real app blurs them.
    debugDisableShadows = false;
    final data = ByteData.sublistView(File(fontPath).readAsBytesSync());
    await tester.runAsync(() async {
      for (final family in [_fontFamily, 'Menlo']) {
        await (FontLoader(family)..addFont(Future.value(data))).load();
      }
      // Flutter's test runner disables automatic loading of bundled fonts.
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    });
    _output.createSync(recursive: true);
  }

  /// Options of a demo client of this recording's language and clock.
  MockOptions demoOptions(
    DevicePlatform platform, {
    Duration? stepDelay,
    int rasterScale = 1,
  }) => MockOptions.demo(
    platform: platform,
    chinese: locale.languageCode == 'zh',
    dark: dark,
    elapsed: () => elapsed,
    fontFamily: _fontFamily,
    stepDelay: stepDelay ?? const Duration(milliseconds: 160),
    rasterScale: rasterScale,
  );

  /// Seeds and starts the public demo client before the recording begins.
  Future<MockKubeDeskClient> startClient(
    DevicePlatform platform, {
    Duration? stepDelay,
    int rasterScale = 1,
  }) async {
    final options = demoOptions(platform, stepDelay: stepDelay, rasterScale: rasterScale);
    final client = _client = MockKubeDeskClient(options: options);
    KubeDeskClient.instance = client;
    final starting = client.start(dataDir: '.');
    await tester.pump(options.stepDelay);
    await starting;
    return client;
  }

  /// Mounts the scene's real widgets in their themed and localized app shell. [builder]
  /// is the `MaterialApp.builder` that wraps its navigator.
  Future<void> mount(
    Widget child, {
    required ThemeData theme,
    required LocalizationsDelegate<dynamic> localizations,
    required List<Locale> supportedLocales,
    GlobalKey<NavigatorState>? navigatorKey,
    Widget? overlay,
    TransitionBuilder? builder,
  }) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: Stack(
          alignment: Alignment.topLeft,
          fit: StackFit.expand,
          children: [
            MaterialApp(
              debugShowCheckedModeBanner: false,
              navigatorKey: navigatorKey,
              locale: locale,
              supportedLocales: supportedLocales,
              localizationsDelegates: [
                localizations,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: _captureTheme(theme),
              // Wraps the navigator: a scene can stand it somewhere on its stage, so
              // that dialogs and menus stay inside the window that opens them.
              builder: builder,
              home: child,
            ),
            // Above the dialogs and menus of the app: another screen on screen.
            // It takes no pointer events; its buttons are pressed by calling them.
            if (overlay != null)
              IgnorePointer(
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  locale: locale,
                  supportedLocales: supportedLocales,
                  localizationsDelegates: [
                    localizations,
                    GlobalMaterialLocalizations.delegate,
                    GlobalWidgetsLocalizations.delegate,
                    GlobalCupertinoLocalizations.delegate,
                  ],
                  theme: _captureTheme(theme),
                  color: Colors.transparent,
                  home: Material(type: MaterialType.transparency, child: overlay),
                ),
              ),
            if (!spec.fixedPointerSize)
              IgnorePointer(
                child: CustomPaint(painter: _PointerPainter(_overlay, touch: spec.touch)),
              ),
          ],
        ),
      ),
    );
  }

  ThemeData _captureTheme(ThemeData theme) {
    TextStyle? useFont(TextStyle? style) => style?.copyWith(fontFamily: _fontFamily);

    ButtonStyle? buttonStyle(ButtonStyle? style) {
      final text = style?.textStyle;
      if (text == null) return style;
      return style!.copyWith(
        textStyle: WidgetStateProperty.resolveWith((states) => useFont(text.resolve(states))),
      );
    }

    return theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: _fontFamily),
      primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: _fontFamily),
      filledButtonTheme: FilledButtonThemeData(style: buttonStyle(theme.filledButtonTheme.style)),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: buttonStyle(theme.outlinedButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(style: buttonStyle(theme.textButtonTheme.style)),
      dialogTheme: theme.dialogTheme.copyWith(
        titleTextStyle: useFont(theme.dialogTheme.titleTextStyle),
        contentTextStyle: useFont(theme.dialogTheme.contentTextStyle),
      ),
      popupMenuTheme: theme.popupMenuTheme.copyWith(
        textStyle: useFont(theme.popupMenuTheme.textStyle),
      ),
      tooltipTheme: theme.tooltipTheme.copyWith(textStyle: useFont(theme.tooltipTheme.textStyle)),
      snackBarTheme: theme.snackBarTheme.copyWith(
        contentTextStyle: useFont(
          theme.snackBarTheme.contentTextStyle ?? theme.textTheme.bodyMedium,
        ),
      ),
    );
  }

  /// Runs [update] once per frame with the progress of [duration], for
  /// content the script animates itself. [update] may move the pointer.
  Future<void> animate(Duration duration, FutureOr<void> Function(double progress) update) =>
      _advance(duration, (t) async => update(t));

  /// Records a period with no scripted user input; app timers keep running.
  Future<void> wait(Duration duration) => _advance(duration);

  /// Places the pointer or touch indicator at a logical position.
  Future<void> place(Offset position) async {
    _position = position;
    if (spec.touch) return;
    final mouse = _mouse;
    if (mouse == null) {
      final pointer = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
      await pointer.addPointer(location: position);
      _mouse = pointer;
    } else {
      await mouse.moveTo(position);
    }
  }

  /// Moves the indicator smoothly to the center of a widget.
  Future<void> moveTo(Finder target, {Duration? duration}) =>
      moveToPoint(tester.getCenter(target), duration: duration);

  /// Moves the pointer along a gentle arc with acceleration and braking. The
  /// time grows with the distance unless [duration] is given.
  Future<void> moveToPoint(Offset end, {Duration? duration, double bend = 0.07}) async {
    final start = _position ?? end;
    final delta = end - start;
    final distance = delta.distance;
    duration ??= Duration(milliseconds: (330 + distance * 0.8).round().clamp(420, 1100));
    final normal = distance == 0 ? Offset.zero : Offset(-delta.dy, delta.dx) / distance;
    final control = Offset.lerp(start, end, 0.5)! + normal * distance * bend;
    await _advance(duration, (t) {
      final e = Curves.easeInOutCubic.transform(t);
      final a = Offset.lerp(start, control, e)!;
      final b = Offset.lerp(control, end, e)!;
      return place(Offset.lerp(a, b, e)!);
    });
  }

  /// Moves to a widget, rests a moment so that the viewer sees the target,
  /// then clicks.
  Future<void> clickOn(
    Finder target, {
    Duration? travel,
    Duration settle = const Duration(milliseconds: 260),
  }) async {
    await moveTo(target, duration: travel);
    await wait(settle);
    await click();
  }

  /// Like [clickOn] for a point on the screen.
  Future<void> clickAtPoint(
    Offset point, {
    Duration? travel,
    Duration settle = const Duration(milliseconds: 260),
  }) async {
    await moveToPoint(point, duration: travel);
    await wait(settle);
    await click();
  }

  /// Drags one finger from [from] to [to] and lifts it.
  Future<void> swipe(
    Offset from,
    Offset to, {
    Duration duration = const Duration(milliseconds: 520),
    Curve curve = Curves.easeInOut,
  }) async {
    final finger = await tester.startGesture(from);
    _fingers = [from];
    await _advance(duration, (t) async {
      final at = Offset.lerp(from, to, curve.transform(t))!;
      _fingers = [at];
      await finger.moveTo(at);
    });
    await finger.up();
    _fingers = const [];
  }

  /// Drags two fingers together by [delta], starting [spread] apart, or
  /// spreads them from [spread] to [endSpread] for a pinch.
  Future<void> twoFingers(
    Offset center, {
    Offset delta = Offset.zero,
    double spread = 120,
    double? endSpread,
    Duration duration = const Duration(milliseconds: 700),
  }) async {
    final a = await tester.startGesture(center - Offset(spread / 2, 0), pointer: 21);
    final b = await tester.startGesture(center + Offset(spread / 2, 0), pointer: 22);
    await _advance(duration, (t) async {
      final e = Curves.easeInOut.transform(t);
      final gap = spread + ((endSpread ?? spread) - spread) * e;
      final middle = center + delta * e;
      final left = middle - Offset(gap / 2, 0);
      final right = middle + Offset(gap / 2, 0);
      _fingers = [left, right];
      await a.moveTo(left);
      await b.moveTo(right);
    });
    await a.up();
    await b.up();
    _fingers = const [];
  }

  /// Presses and holds one finger at [at] for [duration].
  Future<void> hold(Offset at, Duration duration) async {
    final finger = await tester.startGesture(at);
    _fingers = [at];
    await _advance(duration);
    await finger.up();
    _fingers = const [];
  }

  /// Sends a mouse click or touch tap and starts the visible click ripple.
  Future<void> click([Finder? target]) async {
    if (target != null) await place(tester.getCenter(target));
    final position = _position;
    if (position == null) throw StateError('Place the pointer before clicking.');
    _click = position;
    _clickedAt = _elapsed;
    final mouse = _mouse;
    if (mouse != null) {
      await mouse.down(position);
      await mouse.up();
    } else {
      await tester.tapAt(position);
    }
  }

  /// Types text into an editable field with a fixed pause between characters.
  Future<void> type(
    Finder target,
    String text, {
    Duration interval = const Duration(milliseconds: 80),
  }) async {
    var entered = '';
    for (final character in text.characters) {
      entered += character;
      await tester.enterText(target, entered);
      await wait(interval);
    }
  }

  /// Types on the keyboard of the controller, one key press per character,
  /// which the open session sends to the other computer. Use letters, digits
  /// and spaces.
  Future<void> typeKeys(
    String text, {
    Duration interval = const Duration(milliseconds: 90),
  }) async {
    for (final character in text.characters) {
      final key = character == ' '
          ? LogicalKeyboardKey.space
          : LogicalKeyboardKey.findKeyByKeyId(character.toLowerCase().codeUnitAt(0));
      if (key == null) throw ArgumentError('No key for "$character".');
      await tester.sendKeyDownEvent(key, character: character);
      await tester.sendKeyUpEvent(key);
      await wait(interval);
    }
  }

  Future<void> _advance(Duration duration, [Future<void> Function(double)? sample]) async {
    final start = _scriptTime;
    final end = start + duration;
    if (duration < Duration.zero || end > spec.duration) {
      throw ArgumentError('Scene actions exceed the recording duration.');
    }
    while (_frame < spec.frameAt(end)) {
      if (sample != null) {
        final fraction = (_elapsed - start).inMicroseconds / duration.inMicroseconds;
        await sample(fraction.clamp(0.0, 1.0));
      }
      await _capture();
      _frame++;
      final next = Duration(
        microseconds: _frame * Duration.microsecondsPerSecond ~/ spec.fps,
      );
      final step = next - _elapsed;
      _elapsed = next;
      await tester.pump(step);
    }
    _scriptTime = end;
    if (sample != null) await sample(1);
  }

  /// Whether the pointer is over a remote picture of the app with nothing
  /// above it. The app draws the remote cursor there, as it does for a user.
  bool _overRemotePicture(Offset at) {
    final views = find
        .byElementPredicate((e) => e.widget.runtimeType.toString() == 'RemoteVideoView')
        .evaluate()
        .map((e) => e.renderObject)
        .whereType<RenderObject>()
        .toSet();
    if (views.isEmpty) return false;
    for (final entry in tester.hitTestOnBinding(at).path) {
      final target = entry.target;
      if (target is! RenderObject) continue;
      for (RenderObject? node = target; node != null; node = node.parent) {
        if (views.contains(node)) return true;
      }
    }
    return false;
  }

  Future<void> _capture() async {
    beforeFrame?.call();
    final wave = (_elapsed - _clickedAt).inMicroseconds / _waveDuration.inMicroseconds;
    _overlay.value = (
      position: _position,
      click: _click,
      wave: wave,
      fingers: _fingers,
      // The remote cursor the app draws over the remote picture stands for the pointer.
      arrow: spec.touch || _position == null || !_overRemotePicture(_position!),
    );
    await tester.pump();
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final cameraFrame = _camera?._captureFrame();
    final path = '${_output.path}/frame-${_frame.toString().padLeft(6, '0')}.png';
    await tester.runAsync(() async {
      final image = cameraFrame == null && !spec.fixedPointerSize
          ? await boundary.toImage(pixelRatio: spec.pixelRatio)
          : await _captureWithCamera(boundary, cameraFrame);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File(
          path,
        ).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> _finish() async {
    await wait(spec.duration - _scriptTime);
    final keyframes = _camera?._keyframes;
    File('${_output.path}/frames.json').writeAsStringSync(
      jsonEncode({
        'fps': spec.fps,
        'frames': _frame,
        'poster': spec.frameAt(spec.posterAt),
        if (keyframes != null && keyframes.isNotEmpty) 'camera': keyframes,
      }),
    );
  }

  Future<void> _dispose() async {
    // The test framework checks that its own default is back before the test ends.
    debugDisableShadows = true;
    await _mouse?.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await afterDispose?.call();
    _overlay.dispose();
    await _client?.dispose();
  }
}

typedef _PointerFrame = ({
  Offset? position,
  Offset? click,
  double wave,
  List<Offset> fingers,
  bool arrow,
});

class _PointerPainter extends CustomPainter {
  _PointerPainter(this.frame, {required this.touch}) : super(repaint: frame);

  final ValueNotifier<_PointerFrame> frame;
  final bool touch;

  @override
  void paint(Canvas canvas, Size size) => draw(canvas, frame.value, touch: touch);

  static void draw(Canvas canvas, _PointerFrame frame, {required bool touch}) {
    final (:position, :click, :wave, :fingers, :arrow) = frame;
    if (click != null && wave < 1) {
      canvas.drawCircle(
        click,
        9 + 23 * wave,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = const Color(0xFF547BFF).withValues(alpha: 1 - wave),
      );
    }
    if (touch) {
      // A tap shows its finger for a moment; a drag shows one disc per finger.
      final shown = [
        ...fingers,
        if (fingers.isEmpty && click != null && wave < 0.6) click,
      ];
      for (final at in shown) {
        canvas.drawCircle(at, 22, Paint()..color = const Color(0x40101828));
        canvas.drawCircle(at, 18, Paint()..color = const Color(0x66FFFFFF));
        canvas.drawCircle(
          at,
          18,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = const Color(0xCC547BFF),
        );
      }
      return;
    }
    if (position == null || !arrow) return;
    final head = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 21)
      ..lineTo(5.7, 16.3)
      ..lineTo(10.3, 25)
      ..lineTo(14, 23)
      ..lineTo(9.2, 14.7)
      ..lineTo(17, 14.4)
      ..close();
    final path = head.shift(position);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.2
        ..color = Colors.white,
    );
    canvas.drawPath(path, Paint()..color = const Color(0xFF14171C));
  }

  @override
  bool shouldRepaint(_PointerPainter oldDelegate) => oldDelegate.touch != touch;
}
