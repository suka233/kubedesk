import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// Recording dimensions and timing, in logical pixels and simulated time.
class MediaSpec {
  const MediaSpec({
    required this.size,
    required this.pixelRatio,
    required this.fps,
    required this.duration,
    this.posterAt = Duration.zero,
    this.touch = false,
  });

  final Size size;
  final double pixelRatio;
  final int fps;
  final Duration duration;
  final Duration posterAt;
  final bool touch;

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
    timeout: const Timeout(Duration(minutes: 10)),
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
  final _overlay = ValueNotifier<_PointerFrame>((position: null, click: null, wave: 1));

  MockKubeDeskClient? _client;
  TestGesture? _mouse;
  Offset? _position;
  Offset? _click;
  Duration _clickedAt = Duration.zero;
  Duration _elapsed = Duration.zero;
  Duration _scriptTime = Duration.zero;
  int _frame = 0;

  /// Simulated time at the current frame.
  Duration get elapsed => _elapsed;

  /// Called before a frame is painted to refresh content driven by this clock.
  VoidCallback? beforeFrame;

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

  /// Seeds and starts the public demo client before the recording begins.
  Future<MockKubeDeskClient> startClient(DevicePlatform platform) async {
    final options = MockOptions.demo(
      platform: platform,
      chinese: locale.languageCode == 'zh',
      dark: dark,
      elapsed: () => elapsed,
      fontFamily: _fontFamily,
    );
    final client = _client = MockKubeDeskClient(options: options);
    KubeDeskClient.instance = client;
    final starting = client.start(dataDir: '.');
    await tester.pump(options.stepDelay);
    await starting;
    return client;
  }

  /// Mounts the scene's real widgets in their themed and localized app shell.
  Future<void> mount(
    Widget child, {
    required ThemeData theme,
    required LocalizationsDelegate<dynamic> localizations,
    required List<Locale> supportedLocales,
    GlobalKey<NavigatorState>? navigatorKey,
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
              home: child,
            ),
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
    );
  }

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
  Future<void> moveTo(
    Finder target, {
    Duration duration = const Duration(milliseconds: 480),
  }) async {
    final end = tester.getCenter(target);
    final start = _position ?? end;
    await _advance(duration, (t) => place(Offset.lerp(start, end, Curves.easeInOut.transform(t))!));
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

  Future<void> _capture() async {
    beforeFrame?.call();
    final wave = (_elapsed - _clickedAt).inMicroseconds / _waveDuration.inMicroseconds;
    _overlay.value = (position: _position, click: _click, wave: wave);
    await tester.pump();
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final path = '${_output.path}/frame-${_frame.toString().padLeft(6, '0')}.png';
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: spec.pixelRatio);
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
    File('${_output.path}/frames.json').writeAsStringSync(
      jsonEncode({'fps': spec.fps, 'frames': _frame, 'poster': spec.frameAt(spec.posterAt)}),
    );
  }

  Future<void> _dispose() async {
    await _mouse?.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    _overlay.dispose();
    await _client?.dispose();
  }
}

typedef _PointerFrame = ({Offset? position, Offset? click, double wave});

class _PointerPainter extends CustomPainter {
  _PointerPainter(this.frame, {required this.touch}) : super(repaint: frame);

  final ValueNotifier<_PointerFrame> frame;
  final bool touch;

  @override
  void paint(Canvas canvas, Size size) {
    final (:position, :click, :wave) = frame.value;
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
    if (position == null || (touch && position == click && wave >= 1)) return;
    if (touch) {
      canvas.drawCircle(position, 10, Paint()..color = const Color(0xB3547BFF));
      canvas.drawCircle(
        position,
        10,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Colors.white,
      );
      return;
    }
    final arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 21)
      ..lineTo(5.7, 16.3)
      ..lineTo(10.3, 25)
      ..lineTo(14, 23)
      ..lineTo(9.2, 14.7)
      ..lineTo(17, 14.4)
      ..close();
    final path = arrow.shift(position);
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
