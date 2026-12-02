// Renders reference images of the codec entry of the quality menu: the choices with the codec in
// use, the entry after a pick that the other computer can only use from the next connection (the
// toast and the note under the choices), and the entry for a single codec. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;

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
    menuButtonTheme: MenuButtonThemeData(style: withFont(base.menuButtonTheme.style)),
    snackBarTheme: base.snackBarTheme.copyWith(
      contentTextStyle: (base.snackBarTheme.contentTextStyle ?? base.textTheme.bodyMedium)
          ?.copyWith(fontFamily: 'KdShot'),
    ),
    filledButtonTheme: FilledButtonThemeData(style: withFont(base.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: withFont(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: withFont(base.textButtonTheme.style)),
  );
}

Widget _app(Widget child, {required Brightness brightness, required String language}) =>
    RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(brightness),
        locale: Locale(language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: child,
      ),
    );

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shot/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

MockRemoteSession _mac({bool legacy = false}) => MockRemoteSession(
  options: MockOptions.test(videoCodecSwitch: !legacy),
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: '设计部的 MacBook',
  peerPlatform: DevicePlatform.macos,
);

/// Only one codec is on offer.
class _SingleCodecSession extends MockRemoteSession {
  _SingleCodecSession()
    : super(
        options: const MockOptions.test(),
        sessionId: 'shot-2',
        peerId: '482 113 906',
        peerName: '设计部的 MacBook',
        peerPlatform: DevicePlatform.macos,
      );

  @override
  List<VideoCodec> get availableVideoCodecs => const [VideoCodec.vp9];
}

const _window = Size(1100, 720);
const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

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

  Future<MockRemoteSession> open(
    WidgetTester tester, {
    required Brightness brightness,
    required String language,
    MockRemoteSession? session,
  }) async {
    final s = session ?? _mac();
    addTearDown(s.close);
    tester.view
      ..physicalSize = _window
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        WindowScope(
          controls: FakeWindowControls(),
          child: Scaffold(body: SessionPage(session: s)),
        ),
        brightness: brightness,
        language: language,
      ),
    );
    SessionViewState.of(s).toolbarPinned = true;
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(SessionToolbar),
        matching: find.byIcon(Icons.speed_rounded),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('codec-menu')));
    await tester.pumpAndSettle();
    return s;
  }

  for (final (brightness, language, name) in _variants) {
    testWidgets('the codec choices ($name)', (tester) async {
      await open(tester, brightness: brightness, language: language);
      await _save(tester, 'desktop-codec-menu-$name');
    }, skip: !canShoot);

    testWidgets('the codec choices after a pick (HEVC) ($name)', (tester) async {
      await open(tester, brightness: brightness, language: language);
      await tester.tap(find.byKey(const ValueKey('codec-item-hevc')));
      await tester.pumpAndSettle();
      await _save(tester, 'desktop-codec-menu-picked-$name');
    }, skip: !canShoot);

    testWidgets('the pick that applies from the next connection ($name)', (tester) async {
      await open(tester, brightness: brightness, language: language, session: _mac(legacy: true));
      await tester.tap(find.byKey(const ValueKey('codec-item-h264')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // The toast slides in on the frame after the answer arrived.
      await tester.pump(const Duration(milliseconds: 400));
      await _save(tester, 'desktop-codec-next-connection-$name');
    }, skip: !canShoot);

    testWidgets('a single codec ($name)', (tester) async {
      await open(
        tester,
        brightness: brightness,
        language: language,
        session: _SingleCodecSession(),
      );
      await _save(tester, 'desktop-codec-single-$name');
    }, skip: !canShoot);
  }
}
