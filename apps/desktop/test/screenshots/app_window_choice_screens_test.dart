// Renders reference images of the three parts that open a window of a remote app by the window:
// the dialog that asks which windows to open (with the entry for a new one, with many windows,
// without the new one, in a narrow window), what stands in the place of a window's picture
// until the first one has come (waiting, slow, failed, fading out), and the island's menu with
// "Other windows" open. In Chinese light and dark and in English light. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart' show QualityPreset;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_choice.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_opening_cover.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';

import '../features/session/app_windows/_choice_fixtures.dart';
import '_shot_support.dart';

const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

String _t(Locale locale, String zh, String en) => locale.languageCode == 'zh' ? zh : en;

/// The windows of a notes app, with pictures for some.
Future<List<RemoteAppWindowChoice>> _windows(WidgetTester tester, Locale locale) async {
  final pictures = (await tester.runAsync(
    () => Future.wait([
      fakeThumbnail(const Color(0xFF3B6FD6)),
      fakeThumbnail(const Color(0xFF2E9E6B)),
      fakeThumbnail(const Color(0xFFD9822B), width: 120, height: 150),
    ]),
  ))!;
  return [
    RemoteAppWindowChoice(
      windowId: 31,
      title: _t(locale, '本周计划', 'Plan for this week'),
      frontmost: true,
      thumbnail: pictures[0],
    ),
    RemoteAppWindowChoice(
      windowId: 32,
      title: _t(
        locale,
        '会议纪要 — 设计评审（第三轮，含全部修改意见）',
        'Meeting notes — design review, third round, with all changes',
      ),
      thumbnail: pictures[1],
    ),
    const RemoteAppWindowChoice(windowId: 33, title: ''),
    RemoteAppWindowChoice(
      windowId: 34,
      title: _t(locale, '购物清单', 'Shopping list'),
      thumbnail: pictures[2],
    ),
  ];
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Brings the picker up over an empty window of [size].
Future<void> _showPicker(
  WidgetTester tester, {
  required Locale locale,
  required Brightness brightness,
  required List<RemoteAppWindowChoice> windows,
  required bool canOpenNewWindow,
  Size size = const Size(760, 700),
}) async {
  final icon = (await tester.runAsync(fakeAppIcon))!;
  shotSize(tester, size);
  await tester.pumpWidget(shotApp(const SizedBox.expand(), brightness: brightness, locale: locale));
  unawaited(
    showRemoteAppWindowPicker(
      tester.element(find.byType(Scaffold)),
      appName: _t(locale, '备忘录', 'Notes'),
      appIcon: icon,
      windows: windows,
      canOpenNewWindow: canOpenNewWindow,
    ),
  );
  await tester.pumpAndSettle();
}

/// A stand-in for the picture of a window of a notes app, as it would be sent.
class _FakePicture extends StatelessWidget {
  const _FakePicture({required this.dark});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    final paper = dark ? const Color(0xFF26282D) : const Color(0xFFFFFDF6);
    final ink = dark ? const Color(0xFFD7D9DE) : const Color(0xFF2B2B2B);
    return ColoredBox(
      color: paper,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(36, 64, 36, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 220,
              height: 16,
              decoration: BoxDecoration(
                color: ink.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 24),
            for (var i = 0; i < 9; i++) ...[
              Container(
                width: i.isEven ? 420 : 340,
                height: 9,
                decoration: BoxDecoration(
                  color: ink.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 14),
            ],
          ],
        ),
      ),
    );
  }
}

/// A window of the remote app as it is drawn here, on a plain backdrop.
class _WindowFrame extends StatelessWidget {
  const _WindowFrame({required this.size, required this.dark, required this.child});

  final Size size;
  final bool dark;
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: dark ? const Color(0xFF16213A) : const Color(0xFFBFD7F2),
    child: Center(
      child: Container(
        width: size.width,
        height: size.height,
        clipBehavior: Clip.antiAlias,
        // A hairline where the window ends, and nothing else: the shadow of a window is the
        // system's, and is not drawn here.
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x1F000000), width: 0.5),
        ),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12)),
        child: child,
      ),
    ),
  );
}

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    final dark = brightness == Brightness.dark;

    // The picker ------------------------------------------------------------------

    testWidgets('the picker with the new window and four windows, $tag', (tester) async {
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: await _windows(tester, locale),
        canOpenNewWindow: true,
      );
      await saveShot(tester, 'picker-new-window-$tag');
    }, skip: !canShoot);

    testWidgets('the picker with two windows chosen, and the choice remembered, $tag', (
      tester,
    ) async {
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: await _windows(tester, locale),
        canOpenNewWindow: true,
      );
      // The way a person with a keyboard gets here: down to the first window, Space, down,
      // down, Space.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.tap(find.byKey(const ValueKey('window-picker-remember')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-chosen-$tag');
    }, skip: !canShoot);

    testWidgets('the picker where the app cannot open a new window, $tag', (tester) async {
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: await _windows(tester, locale),
        canOpenNewWindow: false,
      );
      await saveShot(tester, 'picker-windows-only-$tag');
    }, skip: !canShoot);

    testWidgets('the picker with many windows, scrolled to the cursor, $tag', (tester) async {
      final few = await _windows(tester, locale);
      final windows = [
        ...few,
        for (var i = 0; i < 14; i++)
          RemoteAppWindowChoice(
            windowId: 40 + i,
            title: _t(locale, '笔记 ${i + 1}', 'Note ${i + 1}'),
          ),
      ];
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: windows,
        canOpenNewWindow: true,
        size: const Size(760, 640),
      );
      for (var i = 0; i < 9; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-many-$tag');
    }, skip: !canShoot);

    testWidgets('the picker in a narrow window, $tag', (tester) async {
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: await _windows(tester, locale),
        canOpenNewWindow: true,
        size: const Size(340, 640),
      );
      await saveShot(tester, 'picker-narrow-$tag');
    }, skip: !canShoot);

    testWidgets('the picker with nothing to open, $tag', (tester) async {
      await _showPicker(
        tester,
        locale: locale,
        brightness: brightness,
        windows: const [],
        canOpenNewWindow: false,
        size: const Size(760, 560),
      );
      await saveShot(tester, 'picker-empty-$tag');
    }, skip: !canShoot);

    // What stands in the place of the picture ----------------------------------------

    /// The cover over a window at [at], with the island on top as it is in a real window.
    Widget coverWindow({
      required Uint8List icon,
      required bool pictureShown,
      String? failure,
      VoidCallback? onRetry,
      String? title,
    }) => _WindowFrame(
      size: const Size(560, 380),
      dark: dark,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Colors.black),
          _FakePicture(dark: dark),
          AppWindowOpeningCover(
            appName: _t(locale, '备忘录', 'Notes'),
            appIcon: icon,
            windowTitle: title,
            pictureShown: pictureShown,
            failure: failure,
            onRetry: onRetry,
          ),
          AppWindowIsland(
            presence: AppWindowPresence.foreground,
            appName: _t(locale, '备忘录', 'Notes'),
            onDragStart: () {},
            onMinimize: () {},
            onToggleMaximize: () {},
            onClose: () {},
          ),
        ],
      ),
    );

    Future<Uint8List> icon(WidgetTester tester) async => (await tester.runAsync(fakeAppIcon))!;

    testWidgets('a window waiting for its first picture, $tag', (tester) async {
      shotSize(tester, const Size(700, 480));
      await tester.pumpWidget(
        shotApp(
          coverWindow(
            icon: await icon(tester),
            pictureShown: false,
            title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'opening-waiting-$tag');
      await tester.pump(const Duration(seconds: 4));
    }, skip: !canShoot);

    testWidgets('a window that has waited for more than 3 s, $tag', (tester) async {
      shotSize(tester, const Size(700, 480));
      await tester.pumpWidget(
        shotApp(
          coverWindow(
            icon: await icon(tester),
            pictureShown: false,
            title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump(const Duration(seconds: 3, milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'opening-slow-$tag');
    }, skip: !canShoot);

    testWidgets('a window that could not be opened, $tag', (tester) async {
      shotSize(tester, const Size(700, 480));
      await tester.pumpWidget(
        shotApp(
          coverWindow(
            icon: await icon(tester),
            pictureShown: false,
            failure: _t(locale, '对方电脑没能采集应用的画面', 'The other computer could not capture the app'),
            onRetry: () {},
            title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'opening-failed-$tag');
    }, skip: !canShoot);

    testWidgets('the cover going when the first picture has come, $tag', (tester) async {
      shotSize(tester, const Size(700, 480));
      final png = await icon(tester);
      Widget scene(bool shown) => shotApp(
        coverWindow(icon: png, pictureShown: shown),
        brightness: brightness,
        locale: locale,
      );
      await tester.pumpWidget(scene(false));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(scene(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      await saveShot(tester, 'opening-fading-$tag');
      await tester.pump(const Duration(milliseconds: 300));
    }, skip: !canShoot);

    // The island's menu -----------------------------------------------------------

    Future<void> menuOpen(
      WidgetTester tester, {
      required List<RemoteAppWindowChoice> others,
      required bool canOpenNewWindow,
      bool submenu = true,
    }) async {
      shotSize(tester, const Size(720, 560));
      await tester.pumpWidget(
        shotApp(
          _WindowFrame(
            size: const Size(640, 480),
            dark: dark,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _FakePicture(dark: dark),
                AppWindowIsland(
                  presence: AppWindowPresence.foreground,
                  appName: _t(locale, '备忘录', 'Notes'),
                  deviceName: _t(locale, '设计部的 MacBook', "Design team's MacBook"),
                  connectionDetail: _t(locale, '局域网直连 · 12 毫秒', 'Direct (LAN) · 12 ms'),
                  quality: QualityPreset.auto,
                  keyMapping: true,
                  canQuit: true,
                  otherWindows: others,
                  canOpenNewWindow: canOpenNewWindow,
                  onOpenWindow: (_) {},
                  onOpenNewWindow: () {},
                  onDragStart: () {},
                  onMinimize: () {},
                  onToggleMaximize: () {},
                  onClose: () {},
                  onCloseAll: () {},
                  onRefresh: () {},
                  onFullDesktop: () {},
                  onToggleFullscreen: () {},
                  onKeyMappingChanged: (_) {},
                  onQualityChanged: (_) {},
                  onDockChanged: (_) {},
                  onQuit: () {},
                ),
              ],
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      final island = find.byKey(const ValueKey('app-window-island'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 2));
      addTearDown(mouse.removePointer);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(island));
      await tester.pump(const Duration(milliseconds: 350));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('app-island-more')));
      await _settle(tester);
      if (submenu) {
        await tester.tap(find.byKey(const ValueKey('app-island-other-windows')));
        await _settle(tester);
      }
    }

    List<RemoteAppWindowChoice> others({int extra = 0}) => [
      RemoteAppWindowChoice(
        windowId: 52,
        title: _t(locale, '会议纪要 — 设计评审', 'Meeting notes — design review'),
        frontmost: true,
      ),
      RemoteAppWindowChoice(windowId: 53, title: _t(locale, '购物清单', 'Shopping list')),
      const RemoteAppWindowChoice(windowId: 54, title: ''),
      for (var i = 0; i < extra; i++)
        RemoteAppWindowChoice(
          windowId: 60 + i,
          title: i == 2
              ? _t(
                  locale,
                  '一个比菜单宽得多的窗口标题，要被截断而不是撑开菜单',
                  'A window title that is a lot wider than the menu and is cut short',
                )
              : _t(locale, '笔记 ${i + 1}', 'Note ${i + 1}'),
        ),
    ];

    testWidgets('the menu of the island with the other windows open, $tag', (tester) async {
      await menuOpen(tester, others: others(), canOpenNewWindow: true);
      await saveShot(tester, 'island-other-windows-$tag');
    }, skip: !canShoot);

    testWidgets('the menu of the island, the top, $tag', (tester) async {
      await menuOpen(tester, others: others(), canOpenNewWindow: true, submenu: false);
      await saveShot(tester, 'island-menu-open-windows-$tag');
    }, skip: !canShoot);

    testWidgets('the other windows, many of them, $tag', (tester) async {
      await menuOpen(tester, others: others(extra: 20), canOpenNewWindow: true);
      await saveShot(tester, 'island-other-windows-many-$tag');
    }, skip: !canShoot);
  }
}
