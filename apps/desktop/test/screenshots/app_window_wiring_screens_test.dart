// Renders reference images of the parts that open a window of a remote app, as the real views
// have them: the dialog that asks which windows to open, as it comes up over the session when
// an app with several windows is chosen; the real window of the app before its first picture
// (waiting, slow, failed) and after it, with the island saying so; the island's menu with
// "Other windows" in the real window; and the note a window leaves about asking for one more.
// In Chinese light and dark and in English light. It only runs when KD_SHOT_DIR names a folder
// to write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
//
// A native window is drawn here by its content over a plain backdrop: what the system puts
// around a window is a stand-in. Every pixel inside a window is the real view.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '../features/session/app_windows/_choice_fixtures.dart';
import '../features/session/app_windows/_late_pictures.dart';
import '../features/session/app_windows/_seamless_harness.dart' show SeamlessRig, window;
import '_shot_support.dart';

const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

String _t(Locale locale, String zh, String en) => locale.languageCode == 'zh' ? zh : en;

/// The stand-in desktop the native windows stand on, in logical pixels.
const _desktop = Size(900, 560);

/// Where the window stands on it, and how large it is (the screen has two pixels to each).
const _windowAt = Offset(130, 56);
const _windowSize = Size(640, 440);

class _Scene {
  _Scene(this.rig, this.session);

  final SeamlessRig rig;
  final LateMac session;
}

Future<void> _settle(WidgetTester tester, {int steps = 6}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// The app opened as windows, with one window listed, standing where [_windowAt] says.
Future<_Scene> _start(
  WidgetTester tester,
  Locale locale, {
  required bool dark,
  bool pictures = false,
  AppViewWindowCatalog catalog = const AppViewWindowCatalog(),
}) async {
  final icon = (await tester.runAsync(fakeAppIcon))!;
  final app = WorkspaceApp(
    id: 2,
    name: _t(locale, '备忘录', 'Notes'),
    running: true,
    launchable: true,
    identifier: 'com.example.Notes',
    iconPng: icon,
  );
  final session = LateMac(
    pictures: pictures,
    catalog: catalog,
    peerId: '482113906',
    peerName: _t(locale, '设计部的 MacBook', "Design team's MacBook"),
    appView: MockAppViewOptions(
      apps: [app],
      initialWindows: const [],
      windowFontFamily: 'KdShot',
      chinese: locale.languageCode == 'zh',
      windowsDark: dark,
    ),
  );
  final rig = SeamlessRig.create(session: session);
  unawaited(rig.app.open(app, controls: rig.controls, title: (name) => name));
  await _settle(tester, steps: 4);
  session.simulateAppViewWindows([
    window(
      1,
      title: _t(locale, '本周计划', 'Plan for this week'),
      width: (_windowSize.width * 2).round(),
      height: (_windowSize.height * 2).round(),
      x: 0,
      y: 0,
      active: true,
    ),
  ]);
  await _settle(tester, steps: 4);
  rig.host.moved(rig.view(1), _windowAt * 2);
  rig.host.activatedBy(rig.view(1));
  await _settle(tester);
  return _Scene(rig, session);
}

/// The window on its desktop.
Future<void> _pumpWindow(
  WidgetTester tester,
  _Scene scene, {
  required Locale locale,
  required Brightness brightness,
}) async {
  shotSize(tester, _desktop);
  final dark = brightness == Brightness.dark;
  final window = scene.rig.windows.windowById(1)!;
  await tester.pumpWidget(
    shotApp(
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? const [Color(0xFF16213A), Color(0xFF2B3E66)]
                : const [Color(0xFFBFD7F2), Color(0xFFE8DDF4)],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              left: _windowAt.dx,
              top: _windowAt.dy,
              width: _windowSize.width,
              height: _windowSize.height,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0x1F000000), width: 0.5),
                ),
                child: AppWindowView(windows: scene.rig.windows, window: window),
              ),
            ),
          ],
        ),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await _settle(tester);
}

int _stream(_Scene scene) => scene.rig.windows.windowById(1)!.info.streamId!;

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

AppViewMemory _memory() {
  final memory = AppViewMemory(toolbarIntroduced: true);
  final before = AppViewMemory.instance;
  AppViewMemory.instance = memory;
  addTearDown(() => AppViewMemory.instance = before);
  return memory;
}

/// The island of the window, brought out and its menu open.
Future<void> _openIslandMenu(WidgetTester tester) async {
  final island = find.byKey(const ValueKey('app-window-island'));
  await tester.tapAt(tester.getCenter(island));
  await _settle(tester);
  await tester.tap(find.byKey(const ValueKey('app-island-more')));
  await _settle(tester);
}

List<AppViewWindowChoice> _others(Locale locale) => [
  AppViewWindowChoice(
    windowId: 71,
    title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
    frontmost: true,
  ),
  AppViewWindowChoice(windowId: 72, title: _t(locale, '购物清单', 'Shopping list')),
  const AppViewWindowChoice(windowId: 73, title: ''),
];

/// A mock Mac with an app of several windows, for the dialog that asks which to open.
class _ChoiceMac extends MockRemoteSession {
  _ChoiceMac(this.catalog, {required super.peerName, required List<WorkspaceApp> apps})
    : super(
        options: MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(apps: apps),
        ),
        sessionId: 'shot-choice',
        peerId: '482 113 906',
        peerPlatform: DevicePlatform.macos,
      );

  final AppViewWindowCatalog catalog;

  @override
  AppViewState get appViewState {
    final s = super.appViewState;
    return AppViewState(
      supported: s.supported,
      available: s.available,
      display: s.display,
      windowChoiceSupported: true,
      windowCatalogs: {if (s.display case final display?) display.appViewId: catalog},
    );
  }

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) async => catalog;
}

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    final dark = brightness == Brightness.dark;

    testWidgets('the question that comes up when an app with several windows is chosen, $tag', (
      tester,
    ) async {
      final icon = (await tester.runAsync(fakeAppIcon))!;
      final pictures = (await tester.runAsync(
        () => Future.wait([
          fakeThumbnail(const Color(0xFF3B6FD6)),
          fakeThumbnail(const Color(0xFF2E9E6B)),
          fakeThumbnail(const Color(0xFFD9822B), width: 120, height: 150),
        ]),
      ))!;
      final apps = [
        WorkspaceApp(
          id: 1,
          name: _t(locale, '访达', 'Finder'),
          running: true,
          launchable: true,
          identifier: 'com.apple.finder',
        ),
        WorkspaceApp(
          id: 2,
          name: _t(locale, '备忘录', 'Notes'),
          running: true,
          launchable: true,
          identifier: 'com.example.Notes',
          iconPng: icon,
        ),
      ];
      final session = _ChoiceMac(
        AppViewWindowCatalog(
          canOpenNewWindow: true,
          windows: [
            AppViewWindowChoice(
              windowId: 31,
              title: _t(locale, '本周计划', 'Plan for this week'),
              frontmost: true,
              thumbnailPng: pictures[0],
            ),
            AppViewWindowChoice(
              windowId: 32,
              title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
              thumbnailPng: pictures[1],
            ),
            const AppViewWindowChoice(windowId: 33, title: ''),
            AppViewWindowChoice(
              windowId: 34,
              title: _t(locale, '购物清单', 'Shopping list'),
              thumbnailPng: pictures[2],
            ),
          ],
        ),
        peerName: _t(locale, '设计部的 MacBook', "Design team's MacBook"),
        apps: apps,
      );
      addTearDown(session.close);
      _memory();
      shotSize(tester, const Size(1000, 680));
      tester.view.display.size = const Size(1920, 1080);
      await tester.pumpWidget(
        shotApp(
          WindowScope(
            controls: FakeWindowControls(),
            child: SessionPage(session: session),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      SessionViewState.of(session).toolbarPinned = true;
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-view-entry')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-picker-row-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('window-picker-open')), findsOneWidget);
      await saveShot(tester, 'open-asks-$tag');
      await tester.tap(find.byKey(const ValueKey('window-picker-cancel')));
      await tester.pumpAndSettle();
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window before its first picture, $tag', (tester) async {
      _memory();
      final scene = await _start(tester, locale, dark: dark);
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      await saveShot(tester, 'window-waiting-$tag');

      // The island, close up: it says what it waits for, not how the picture comes in.
      final island = tester.getRect(find.byKey(const ValueKey('app-window-island')));
      final crop = island.inflate(14);
      await saveCrop(
        tester,
        'island-waiting-$tag',
        Rect.fromLTWH(crop.left * 2, crop.top * 2, crop.width * 2, crop.height * 2),
        scale: 3,
      );

      // A few seconds on, with no picture.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      await saveShot(tester, 'window-slow-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window whose picture failed, $tag', (tester) async {
      _memory();
      final scene = await _start(tester, locale, dark: dark);
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      scene.session.simulateDisplayFailure(_stream(scene), 'decode_failed');
      await _settle(tester, steps: 8);
      await saveShot(tester, 'window-failed-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the window once the picture has come, $tag', (tester) async {
      _memory();
      final scene = await _start(tester, locale, dark: dark);
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      scene.session.pictureComes(_stream(scene));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await saveShot(tester, 'window-picture-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the cover halfway out, $tag', (tester) async {
      _memory();
      final scene = await _start(tester, locale, dark: dark);
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      scene.session.pictureComes(_stream(scene));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 100));
      await saveShot(tester, 'window-fading-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the menu of the island with other windows, $tag', (tester) async {
      _memory();
      final scene = await _start(
        tester,
        locale,
        dark: dark,
        pictures: true,
        catalog: AppViewWindowCatalog(canOpenNewWindow: true, windows: _others(locale)),
      );
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      await _openIslandMenu(tester);
      await saveShot(tester, 'island-menu-$tag');
      await tester.tap(find.byKey(const ValueKey('app-island-other-windows')));
      await _settle(tester);
      await saveShot(tester, 'island-other-windows-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the notes about asking for one more window, $tag', (tester) async {
      _memory();
      final scene = await _start(
        tester,
        locale,
        dark: dark,
        pictures: true,
        catalog: AppViewWindowCatalog(canOpenNewWindow: true, windows: _others(locale)),
      );
      scene.session.additionGate = Completer<void>();
      await _pumpWindow(tester, scene, locale: locale, brightness: brightness);
      await _openIslandMenu(tester);
      await tester.tap(find.byKey(const ValueKey('app-island-new-window')));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await saveShot(tester, 'window-note-busy-$tag');
      scene.session.additionError = const KdError('app_view_window_busy', 'busy');
      scene.session.additionGate!.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await saveShot(tester, 'window-note-failed-$tag');
      await tester.pump(const Duration(seconds: 6));
      await _end(tester);
    }, skip: !canShoot);
  }
}
