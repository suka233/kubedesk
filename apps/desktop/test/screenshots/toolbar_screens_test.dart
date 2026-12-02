// Renders reference images of the session toolbar (pinned, collapsed), the menu
// of one display, and a window in full screen (the note about leaving, the tab
// strip sliding in). It only runs when KD_SHOT_DIR names a folder to write them
// to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a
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
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '../windowing/fake_window_host.dart';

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
  options: const MockOptions.test(remoteVirtualDisplays: true),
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

/// Lets the first seconds, in which the toolbar is out whatever the pointer
/// does, pass.
Future<void> _afterIntro(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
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
    testWidgets('toolbar: pinned, collapsed and brought out by its handle ($name)', (tester) async {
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
      final view = SessionViewState.of(s);

      // Pinned: the pin is lit and the toolbar stays out.
      view.toolbarPinned = true;
      await tester.pumpAndSettle();
      await _save(tester, 'toolbar-pinned-$name');

      // Collapsed: only the handle is left.
      view.toolbarPinned = false;
      view.toolbarCollapsed = true;
      await _afterIntro(tester);
      await _save(tester, 'toolbar-collapsed-$name');

      // Resting on the handle brings it out for a while.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(550, 7));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      await _save(tester, 'toolbar-collapsed-revealed-$name');

      // The tooltip of the collapse button.
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('session-toolbar-collapse'))));
      await tester.pump(const Duration(seconds: 1));
      await _save(tester, 'toolbar-collapse-tooltip-$name');
      await mouse.removePointer();
    }, skip: !canShoot);

    testWidgets('the menu of one display ($name)', (tester) async {
      final s = _mac();
      addTearDown(s.close);
      final id = await s.addVirtualDisplay(width: 2560, height: 1440);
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
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pumpAndSettle();
      // A right click on the row of the second display, which the pointer rests on.
      final row = tester.getCenter(find.byKey(const ValueKey('display-item-2')));
      final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await hover.addPointer(location: Offset.zero);
      await hover.moveTo(row);
      await tester.pump();
      await hover.removePointer();
      final click = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await click.down(row);
      await click.up();
      await click.removePointer();
      await tester.pumpAndSettle();
      await _save(tester, 'display-context-menu-$name');

      // On the virtual display, which has one more thing to offer.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final virtualRow = tester.getCenter(find.byKey(ValueKey('display-item-$id')));
      final click2 = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await click2.down(virtualRow);
      await click2.up();
      await click2.removePointer();
      await tester.pumpAndSettle();
      await _save(tester, 'display-context-menu-virtual-$name');
    }, skip: !canShoot);

    testWidgets('a window in full screen ($name)', (tester) async {
      final host = FakeWindowHost(
        caps: const WindowCapabilities(platform: 'macos', multiView: true, leadingInset: 78),
      );
      host.addWindow(0, Offset.zero & _window, kind: WindowKind.main);
      final ws = Workspace(host: host);
      Workspace.instance = ws;
      await ws.init();
      host.emit(const WindowFocusChanged(0, true));
      final s = _mac();
      addTearDown(s.close);
      ws.openSession(s);
      await _size(tester, _window);
      await tester.pumpWidget(
        _app(
          WindowScope(
            controls: ws.mainWindow.controls,
            child: WindowShell(
              workspace: ws,
              window: ws.mainWindow,
              tabBarPosition: TabBarPosition.top,
              tabBuilder: (context, tab) =>
                  tab.session == null ? const SizedBox() : SessionPage(session: tab.session!),
            ),
          ),
          brightness: brightness,
          language: language,
        ),
      );
      await tester.pump();
      await _afterIntro(tester);
      await _save(tester, 'window-$name');

      host.emit(const WindowFullscreenChanged(0, true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _save(tester, 'fullscreen-hint-$name');

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _save(tester, 'fullscreen-$name');

      // The pointer rests at the very top: the strip slides over the picture.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(300, 1));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await _save(tester, 'fullscreen-strip-$name');
      await mouse.removePointer();
    }, skip: !canShoot);
  }
}
