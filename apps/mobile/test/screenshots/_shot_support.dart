// Shared by the screenshot tests of the phone app: the font with Chinese glyphs, the frame the
// picture is cut from, and the writing of the PNG. The tests that use it only run when
// KD_SHOT_DIR names a folder to write to and a system font with Chinese glyphs exists
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../features/account/_account_harness.dart';
import '../support/cast_fakes.dart';
import '../support/harness.dart';
import '../support/second_screen_fakes.dart';

final shotDir = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// Whether this run was asked for pictures, and can draw them.
bool get canShoot => shotDir != null && File(_fontPath).existsSync();

/// Lends the test engine a font with Chinese glyphs, and the real icon font.
Future<void> loadShotFonts() async {
  if (!canShoot) return;
  final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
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
  final root = Platform.environment['FLUTTER_ROOT'] ?? '/opt/homebrew/share/flutter';
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final loader = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
    await loader.load();
  }
}

/// The buttons of the app theme carry a label style without a font family, which the test engine
/// draws with a font that has no Chinese glyphs. Give them the text theme's resolved family.
ThemeData _withLabelFont(ThemeData theme) {
  final family = theme.textTheme.labelLarge?.fontFamily;
  ButtonStyle fixed(ButtonStyle? style) => (style ?? const ButtonStyle()).copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => (style?.textStyle?.resolve(states) ?? theme.textTheme.labelLarge)?.copyWith(
        fontFamily: family,
      ),
    ),
  );
  return theme.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: fixed(theme.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: fixed(theme.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: fixed(theme.textButtonTheme.style)),
  );
}

/// Starts the app (a spy client, so that the test can script it) with [home] inside the frame of
/// the picture. [size] is the window in logical pixels; the picture is drawn twice as sharp.
Future<AccountSpyClient> startShot(
  WidgetTester tester,
  Widget Function(BuildContext) home, {
  required String? account,
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = const Size(390, 760),
  void Function(AccountSpyClient client)? setup,
}) async {
  final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
  final client =
      await pumpMobileApp(
            tester,
            const SizedBox.shrink(),
            settings: settings,
            account: account,
            devicePixelRatio: 2,
            size: size,
            createClient: (options) {
              final client = AccountSpyClient(options: options);
              setup?.call(client);
              return client;
            },
          )
          as AccountSpyClient;
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: KdApp(
        casts: client.cast,
        home: Builder(
          builder: (context) =>
              Theme(data: _withLabelFont(Theme.of(context)), child: home(context)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return client;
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

/// Starts the app on a client whose casting is [cast] (a new [FakeCast] when null) with [home]
/// inside the frame of the picture, in the look asked for. Unlike [startShot] it does not wait
/// for the page to come to rest, since the pages of casting have bars and spinners that move for
/// ever; it lets the first animations run instead.
Future<FakeCast> startCastShot(
  WidgetTester tester,
  Widget Function(BuildContext) home, {
  FakeCast? cast,
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = const Size(390, 844),
  double textScale = 1,
  DevicePlatform platform = DevicePlatform.android,
}) async {
  final fake = cast ?? FakeCast();
  final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
  final client = await pumpMobileApp(
    tester,
    const SizedBox.shrink(),
    settings: settings,
    account: null,
    platform: platform,
    devicePixelRatio: 2,
    size: size,
    textScale: textScale,
    createClient: (options) => FakeCastClient(fake, options: options),
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: KdApp(
        casts: client.cast,
        home: Builder(
          builder: (context) =>
              Theme(data: _withLabelFont(Theme.of(context)), child: home(context)),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return fake;
}

/// The same for a plain mock client, for the pages that need the mock's own casts; [prepare] runs
/// before the page is built.
Future<MockKubeDeskClient> startMockShot(
  WidgetTester tester,
  Widget Function(BuildContext) home, {
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = const Size(390, 844),
  double textScale = 1,
  Future<void> Function(MockKubeDeskClient client)? prepare,
}) async {
  final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
  final client = await pumpMobileApp(
    tester,
    const SizedBox.shrink(),
    settings: settings,
    account: null,
    devicePixelRatio: 2,
    size: size,
    textScale: textScale,
  );
  // What the page needs from the client before it is built (a cast on offer).
  await prepare?.call(client);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: KdApp(
        casts: client.cast,
        home: Builder(
          builder: (context) =>
              Theme(data: _withLabelFont(Theme.of(context)), child: home(context)),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return client;
}

/// A page as the app shows it when it was opened from another one: pushed on a blank page, so that
/// it has the way back in its bar. Used as the `home` of the starters below.
Widget Function(BuildContext) asRoute(Widget Function(BuildContext) page) =>
    (context) => _Pushed(page: page);

class _Pushed extends StatefulWidget {
  const _Pushed({required this.page});

  final Widget Function(BuildContext) page;

  @override
  State<_Pushed> createState() => _PushedState();
}

class _PushedState extends State<_Pushed> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (route) =>
                Theme(data: _withLabelFont(Theme.of(route)), child: widget.page(route)),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Color(0x00000000));
}

/// The same as [startMockShot] for the pages that show second screens: the client's second
/// screens are [fake], and [platform] is what it says it runs on.
Future<FakeSecondScreen> startSecondShot(
  WidgetTester tester,
  Widget Function(BuildContext) home, {
  FakeSecondScreen? fake,
  required LanguageSetting language,
  required ThemeSetting theme,
  Size size = const Size(390, 844),
  double textScale = 1,
  DevicePlatform platform = DevicePlatform.android,
}) async {
  final api = fake ?? FakeSecondScreen();
  addTearDown(api.dispose);
  final settings = AppSettings(serverAddress: kTestServer, language: language, theme: theme);
  final client = await pumpMobileApp(
    tester,
    const SizedBox.shrink(),
    settings: settings,
    account: null,
    platform: platform,
    devicePixelRatio: 2,
    size: size,
    textScale: textScale,
    createClient: (options) => FakeSecondScreenClient(api, options: options),
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: KdApp(
        casts: client.cast,
        home: Builder(
          builder: (context) =>
              Theme(data: _withLabelFont(Theme.of(context)), child: home(context)),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return api;
}
