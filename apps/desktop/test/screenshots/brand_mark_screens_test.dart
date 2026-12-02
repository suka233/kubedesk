// Renders reference images of the brand mark: a size chart on light and dark
// grounds, the welcome page and the home page. It only runs when KD_SHOT_DIR
// names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/home/_harness.dart' as home;
import '../features/onboarding/_harness.dart' as welcome;

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// The theme of the app, with a font that has Chinese glyphs, so that the text
/// in the image can be read (tests draw with a box font otherwise).
ThemeData _theme(Brightness brightness) {
  final base = brightness == Brightness.dark ? KdTheme.dark() : KdTheme.light();
  ButtonStyle? withFont(ButtonStyle? style) => style?.copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => style.textStyle?.resolve(states)?.copyWith(fontFamily: 'KdShot'),
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'KdShot'),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'KdShot'),
    filledButtonTheme: FilledButtonThemeData(style: withFont(base.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: withFont(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: withFont(base.textButtonTheme.style)),
  );
}

Widget _app(Widget child, {Brightness brightness = Brightness.light}) => RepaintBoundary(
  key: _boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _theme(brightness),
    locale: const Locale('zh'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Scaffold(body: child),
  ),
);

void _size(WidgetTester tester, Size size, {double ratio = 1}) {
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = size * ratio;
  addTearDown(tester.view.reset);
}

Future<void> _save(WidgetTester tester, String name) async {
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

/// The mark at the sizes it is used at and a few around them.
Widget _sizeChart() => Builder(
  builder: (context) => Container(
    color: context.kd.canvas,
    padding: const EdgeInsets.all(24),
    alignment: Alignment.topLeft,
    child: Wrap(
      spacing: 20,
      runSpacing: 20,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        for (final s in [16.0, 20.0, 24.0, 28.0, 32.0, 40.0, 48.0, 52.0, 56.0, 64.0, 96.0, 128.0])
          BrandMark(size: s),
      ],
    ),
  ),
);

void main() {
  final canShoot = _shot != null && File(_fontPath).existsSync();

  setUpAll(() async {
    if (!canShoot) return;
    final font = FontLoader('KdShot')
      ..addFont(Future.value(ByteData.sublistView(File(_fontPath).readAsBytesSync())));
    await font.load();
    // Tests draw icons with a box font unless the real one is loaded.
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('size chart on a ${brightness.name} ground', (tester) async {
      _size(tester, const Size(640, 330), ratio: 2);
      await tester.pumpWidget(_app(_sizeChart(), brightness: brightness));
      await tester.pump();
      await _save(tester, 'brand-mark-sizes-${brightness.name}');
    }, skip: !canShoot);
  }

  testWidgets('welcome page', (tester) async {
    await welcome.TestEnv.create(platform: DevicePlatform.macos);
    _size(tester, const Size(940, 720), ratio: 2);
    await tester.pumpWidget(_app(OnboardingPage(onFinished: () {})));
    await tester.pumpAndSettle();
    await _save(tester, 'desktop-light-zh-welcome');
  }, skip: !canShoot);

  testWidgets('home page', (tester) async {
    await home.createEnv(tester);
    _size(tester, const Size(1100, 720), ratio: 2);
    await tester.pumpWidget(_app(const HomePage()));
    await tester.pumpAndSettle();
    await _save(tester, 'desktop-light-zh-home');
  }, skip: !canShoot);
}
