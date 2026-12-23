import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_remote_apps.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';

import '../../windowing/fake_window_host.dart';
import '../onboarding/_harness.dart';
import '_settings_harness.dart';

AppDesktopMemory _memory({bool withApps = true}) {
  final memory = AppDesktopMemory();
  if (withApps) {
    memory
      ..noteUsed(
        'office-mac',
        'com.tencent.xinWeChat',
        appName: 'WeChat',
        deviceName: 'MacBook',
        at: DateTime.utc(2026, 12, 2),
      )
      ..noteUsed(
        'office-mac',
        'com.google.Chrome',
        appName: 'Google Chrome',
        deviceName: 'MacBook',
        iconPng: Uint8List.fromList([1]),
        at: DateTime.utc(2026, 12, 1),
      )
      ..rememberShortcut(
        'home-mac',
        'com.apple.Notes',
        placement: ShortcutPlacement.menu,
        name: 'Notes (Home Mac)',
        appName: 'Notes',
        deviceName: 'Home Mac',
      );
  }
  return memory;
}

Future<void> _pump(
  WidgetTester tester,
  AppDesktopMemory? memory, {
  AppViewMemory? island,
  bool? isMac,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  setTestSize(tester, const Size(800, 1200));
  await tester.pumpWidget(
    harness(
      SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: RemoteAppsSettingsSection(memory: memory, island: island, isMac: isMac),
      ),
      locale: locale,
      brightness: brightness,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('keeping the program in the tray is on, and the switch is remembered', (
    tester,
  ) async {
    final memory = _memory();
    await _pump(tester, memory, isMac: false);
    expect(find.text('Keep in the tray when the main window is closed'), findsOneWidget);
    expect(
      tester.widget<Switch>(find.byKey(const ValueKey('settings-keep-in-tray'))).value,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('settings-keep-in-tray')));
    await tester.pumpAndSettle();
    expect(memory.keepInTray, isFalse);
    expect(
      tester.widget<Switch>(find.byKey(const ValueKey('settings-keep-in-tray'))).value,
      isFalse,
    );
  });

  testWidgets('on a Mac it is the menu bar', (tester) async {
    await _pump(tester, _memory(), isMac: true);
    expect(find.text('Keep in the menu bar when the main window is closed'), findsOneWidget);
    expect(find.text('Keep in the tray when the main window is closed'), findsNothing);
  });

  testWidgets('each app of each computer is on the list with its notifications on', (tester) async {
    final memory = _memory();
    await _pump(tester, memory, isMac: false);
    expect(find.text('WeChat'), findsOneWidget);
    expect(find.text('Google Chrome'), findsOneWidget);
    expect(find.text('Notes'), findsOneWidget);
    expect(find.text('MacBook'), findsNWidgets(2));
    expect(find.text('Home Mac'), findsOneWidget);
    for (final (peer, app) in const [
      ('office-mac', 'com.tencent.xinWeChat'),
      ('office-mac', 'com.google.Chrome'),
      ('home-mac', 'com.apple.Notes'),
    ]) {
      expect(
        tester.widget<Switch>(find.byKey(ValueKey('settings-app-notifications-$peer-$app'))).value,
        isTrue,
      );
    }
    // The one used last is first.
    expect(
      tester.getTopLeft(find.text('WeChat')).dy < tester.getTopLeft(find.text('Google Chrome')).dy,
      isTrue,
    );
    // An app with a shortcut says so.
    expect(find.text('Shortcut'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-app-shortcut-home-mac-com.apple.Notes')),
      findsOneWidget,
    );
  });

  testWidgets('turning notifications off for one app of one computer leaves the others', (
    tester,
  ) async {
    final memory = _memory();
    await _pump(tester, memory, isMac: false);
    await tester.tap(
      find.byKey(const ValueKey('settings-app-notifications-office-mac-com.tencent.xinWeChat')),
    );
    await tester.pumpAndSettle();
    expect(memory.notificationsOn('office-mac', 'com.tencent.xinWeChat'), isFalse);
    expect(memory.notificationsOn('office-mac', 'com.google.Chrome'), isTrue);
    expect(memory.notificationsOn('home-mac', 'com.apple.Notes'), isTrue);
    expect(
      tester
          .widget<Switch>(
            find.byKey(
              const ValueKey('settings-app-notifications-office-mac-com.tencent.xinWeChat'),
            ),
          )
          .value,
      isFalse,
    );
    // And on again.
    await tester.tap(
      find.byKey(const ValueKey('settings-app-notifications-office-mac-com.tencent.xinWeChat')),
    );
    await tester.pumpAndSettle();
    expect(memory.notificationsOn('office-mac', 'com.tencent.xinWeChat'), isTrue);
  });

  testWidgets('says that not every notification can be had', (tester) async {
    await _pump(tester, _memory(), isMac: false);
    expect(find.textContaining('a notification can be missed'), findsOneWidget);
  });

  testWidgets('with no app used yet it says where they will be', (tester) async {
    await _pump(tester, _memory(withApps: false), isMac: false);
    expect(find.byKey(const ValueKey('settings-app-notifications-empty')), findsOneWidget);
    expect(find.text('The remote apps you use will be listed here.'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
  });

  testWidgets('is in Chinese too', (tester) async {
    await _pump(tester, _memory(), isMac: false, locale: const Locale('zh'));
    expect(find.text('远程应用'), findsOneWidget);
    expect(find.text('关闭主窗口后留在托盘'), findsOneWidget);
    expect(find.text('远程应用的通知'), findsOneWidget);
    expect(find.textContaining('不保证一条不漏'), findsOneWidget);
    expect(find.text('有快捷方式'), findsOneWidget);
  });

  testWidgets('the island is a capsule that comes out by itself, and both can be changed', (
    tester,
  ) async {
    const capsule = ValueKey('settings-island-style-capsule');
    const bar = ValueKey('settings-island-style-bar');
    final semantics = tester.ensureSemantics();
    final island = AppViewMemory();
    await _pump(tester, null, island: island);
    expect(find.text('Island style'), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(capsule)),
      isSemantics(label: 'Capsule', isChecked: true),
    );
    expect(tester.getSemantics(find.byKey(bar)), isSemantics(label: 'Thin bar', isChecked: false));

    await tester.tap(find.byKey(bar));
    await tester.pumpAndSettle();
    expect(island.islandStyle, AppIslandStyle.bar);
    expect(tester.getSemantics(find.byKey(capsule)), isSemantics(isChecked: false));
    expect(tester.getSemantics(find.byKey(bar)), isSemantics(isChecked: true));

    const hover = ValueKey('settings-island-hover');
    expect(tester.widget<Switch>(find.byKey(hover)).value, isTrue);
    await tester.tap(find.byKey(hover));
    await tester.pumpAndSettle();
    expect(island.islandHoverExpand, isFalse);
    expect(tester.widget<Switch>(find.byKey(hover)).value, isFalse);
    semantics.dispose();
  });

  testWidgets('the small windows show the island in their middle', (tester) async {
    await _pump(tester, null, island: AppViewMemory());
    for (final style in AppIslandStyle.values) {
      final option = find.byKey(ValueKey('settings-island-style-${style.name}'));
      final island = find.descendant(
        of: option,
        matching: find.byKey(const ValueKey('app-window-island')),
      );
      expect(tester.getCenter(island).dx, moreOrLessEquals(tester.getCenter(option).dx));
    }
  });

  testWidgets('the look of the island can be chosen with the keyboard', (tester) async {
    final island = AppViewMemory();
    await _pump(tester, null, island: island);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(island.islandStyle, AppIslandStyle.bar);
  });

  testWidgets('the island is in Chinese too, and in a narrow window', (tester) async {
    await _pump(tester, null, island: AppViewMemory(), locale: const Locale('zh'));
    for (final text in ['灵动岛样式', '胶囊', '细条', '鼠标移上去时自动展开']) {
      expect(find.text(text), findsOneWidget);
    }
    tester.view.physicalSize = const Size(420, 900);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the settings page has the island only where apps have windows of their own', (
    tester,
  ) async {
    await TestEnv.create();
    final registry = RemoteAppViewRegistry();
    final before = RemoteAppViewRegistry.instance;
    RemoteAppViewRegistry.instance = registry;
    AppViewMemory.instance = AppViewMemory();
    addTearDown(() {
      RemoteAppViewRegistry.instance = before;
      AppViewMemory.instance = null;
    });
    await pumpSettingsPage(tester);
    expect(find.text('Island style'), findsNothing);
    registry.windows = RemoteAppWindows(FakeWindowHost());
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpSettingsPage(tester);
    expect(find.text('Island style'), findsOneWidget);
  });

  testWidgets('is not there where the program has no tray and no notifications to give', (
    tester,
  ) async {
    await _pump(tester, null);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('is in the settings page where there is a desktop', (tester) async {
    await TestEnv.create();
    final memory = AppDesktopMemory.instance = _memory();
    addTearDown(() => AppDesktopMemory.instance = null);
    await pumpSettingsPage(tester);
    expect(find.text('Remote apps'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-keep-in-tray')), findsOneWidget);
    expect(memory.keepInTray, isTrue);
    AppDesktopMemory.instance = null;
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpSettingsPage(tester);
    expect(find.byKey(const ValueKey('settings-keep-in-tray')), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
  });
}
