// Renders reference images of the input method choice in the more menu, the
// mark of the other computer's input source, and the notice that something was
// copied to this computer. It only runs when KD_SHOT_DIR names a folder to write
// them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a
// macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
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
    tooltipTheme: base.tooltipTheme.copyWith(
      textStyle: (base.tooltipTheme.textStyle ?? const TextStyle(color: Colors.white, fontSize: 12))
          .copyWith(fontFamily: 'KdShot'),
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

Future<void> _size(WidgetTester tester, Size size) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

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

MockRemoteSession _mac() => MockRemoteSession(
  options: const MockOptions.test(),
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: '设计部的 MacBook',
  peerPlatform: DevicePlatform.macos,
);

const _window = Size(1100, 720);
const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// The words the shots look for, by language.
const _words = {
  'zh': (more: '输入法', remote: '用远端输入法', shortcuts: 'Mac 风格快捷键'),
  'en': (
    more: 'Input method',
    remote: "Use the other computer's input method",
    shortcuts: 'Mac-style shortcuts',
  ),
};

Future<MockRemoteSession> _open(WidgetTester tester, Brightness brightness, String language) async {
  final s = _mac();
  addTearDown(s.close);
  await _size(tester, _window);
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
  return s;
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.more_horiz_rounded),
    ),
  );
  await tester.pumpAndSettle();
}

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

  for (final (brightness, language, name) in _variants) {
    final words = _words[language]!;

    testWidgets('the more menu offers the input method and the Mac-style shortcuts ($name)', (
      tester,
    ) async {
      await _open(tester, brightness, language);
      await _openMore(tester);
      await _save(tester, 'more-menu-$name');

      await tester.tap(find.text(words.more));
      await tester.pumpAndSettle();
      await _save(tester, 'input-method-menu-$name');
    }, skip: !canShoot);

    testWidgets('the other computer\'s input source in the toolbar ($name)', (tester) async {
      final s = await _open(tester, brightness, language);
      await _openMore(tester);
      await tester.tap(find.text(words.more));
      await tester.pumpAndSettle();
      await tester.tap(find.text(words.remote));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(s.inputMethodMode, InputMethodMode.remote);
      await _save(tester, 'remote-input-source-chinese-$name');

      // The pointer rests on the mark: the tooltip names the source.
      final mark = find.byKey(const ValueKey('session-input-source'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(mark));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      await _save(tester, 'remote-input-source-tooltip-$name');

      await mouse.moveTo(Offset.zero);
      await tester.tap(mark);
      await tester.pumpAndSettle();
      await _save(tester, 'remote-input-source-ascii-$name');
      await mouse.removePointer();
    }, skip: !canShoot);

    testWidgets('the notice that something was copied here ($name)', (tester) async {
      final s = await _open(tester, brightness, language);
      s.simulateClipboardReceived('明天下午三点的评审会议链接 https://example.com/room/42');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await _save(tester, 'clipboard-note-$name');

      // Several at once share the notice.
      s.simulateClipboardReceived('第二段');
      await tester.pump(const Duration(milliseconds: 200));
      s.simulateClipboardReceived('quarterly-report-final.xlsx');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await _save(tester, 'clipboard-note-merged-$name');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    }, skip: !canShoot);

    testWidgets('the clipboard button while sync is off and on ($name)', (tester) async {
      final s = await _open(tester, brightness, language);
      await s.clipboard.setEnabled(false);
      await tester.pumpAndSettle();
      await _save(tester, 'clipboard-off-$name');
      await s.clipboard.setEnabled(true);
      await tester.pumpAndSettle();
      await _save(tester, 'clipboard-on-$name');
    }, skip: !canShoot);
  }
}
