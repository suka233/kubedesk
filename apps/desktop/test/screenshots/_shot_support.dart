// Shared by the screenshot tests: the app theme with a font that has Chinese glyphs, the frame
// the picture is cut from, and the writing of the PNG. The tests that use it only run when
// KD_SHOT_DIR names a folder to write to and a system font with Chinese glyphs exists
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

final shotDir = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _symbolsPath =
    Platform.environment['KD_SHOT_SYMBOLS_FONT'] ?? '/System/Library/Fonts/Apple Symbols.ttf';
final _boundary = GlobalKey();

/// Where the glyphs that the text font lacks (the Mac modifier keys) come from.
const _symbolFallback = ['KdShotSymbols'];

/// Whether this run was asked for pictures, and can draw them.
bool get canShoot => shotDir != null && File(_fontPath).existsSync();

/// Lends the test engine a font with Chinese glyphs, and the real icon font.
Future<void> loadShotFonts() async {
  if (!canShoot) return;
  final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
  for (final family in ['KdShot', 'Menlo', 'SF Mono', 'Roboto Mono']) {
    final font = FontLoader(family)..addFont(Future.value(bytes));
    await font.load();
  }
  final root = Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter';
  final symbols = File(_symbolsPath);
  if (symbols.existsSync()) {
    final loader = FontLoader('KdShotSymbols')
      ..addFont(Future.value(ByteData.sublistView(symbols.readAsBytesSync())));
    await loader.load();
  }
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final loader = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
    await loader.load();
  }
}

/// The theme of the app, with the font of [loadShotFonts], also on the buttons.
ThemeData shotTheme(Brightness brightness) {
  final base = brightness == Brightness.dark ? KdTheme.dark() : KdTheme.light();
  ButtonStyle? withFont(ButtonStyle? style) => style?.copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => style.textStyle
          ?.resolve(states)
          ?.copyWith(fontFamily: 'KdShot', fontFamilyFallback: _symbolFallback),
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'KdShot', fontFamilyFallback: _symbolFallback),
    primaryTextTheme: base.primaryTextTheme.apply(
      fontFamily: 'KdShot',
      fontFamilyFallback: _symbolFallback,
    ),
    tooltipTheme: base.tooltipTheme.copyWith(
      textStyle: (base.tooltipTheme.textStyle ?? const TextStyle(color: Colors.white, fontSize: 12))
          .copyWith(fontFamily: 'KdShot', fontFamilyFallback: _symbolFallback),
    ),
    snackBarTheme: base.snackBarTheme.copyWith(
      contentTextStyle: base.snackBarTheme.contentTextStyle?.copyWith(
        fontFamily: 'KdShot',
        fontFamilyFallback: _symbolFallback,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(style: withFont(base.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: withFont(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: withFont(base.textButtonTheme.style)),
  );
}

/// [child] in the app theme and language, inside the frame a picture is cut from.
Widget shotApp(Widget child, {required Brightness brightness, required Locale locale}) =>
    RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: shotTheme(brightness),
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: child),
      ),
    );

/// Sets the size of the window, drawn twice as sharp.
void shotSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Writes the frame as `$shotDir/[name].png`.
Future<void> saveShot(WidgetTester tester, String name) async {
  await tester.pump();
  // Pictures are decoded off the frame loop; give them a moment, then draw again.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$shotDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// Writes a part of the frame as `$shotDir/[name].png`, blown up [scale] times with no
/// smoothing so that single pixels can be seen. [crop] is in the pixels of the screen.
Future<void> saveCrop(WidgetTester tester, String name, Rect crop, {int scale = 4}) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      crop,
      Rect.fromLTWH(0, 0, crop.width * scale, crop.height * scale),
      Paint()..filterQuality = FilterQuality.none,
    );
    final blown = await recorder.endRecording().toImage(
      (crop.width * scale).round(),
      (crop.height * scale).round(),
    );
    final data = await blown.toByteData(format: ui.ImageByteFormat.png);
    File('$shotDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}
