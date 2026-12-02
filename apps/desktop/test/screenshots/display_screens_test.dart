// Renders reference images of the multi-display features: the display menu,
// the tiled view, the host switch and the host panel. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/settings/settings_host_security.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/host/_host_harness.dart';
import '../features/onboarding/_harness.dart' show TestEnv;
import '../features/session/_harness.dart' show FakeWindowControls;

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

/// The theme of the app, with a font that has Chinese glyphs, so that the text
/// in the image can be read (tests draw with a box font otherwise).
ThemeData _theme() {
  final base = KdTheme.light();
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

Widget _app(Widget child, {WindowControls? controls}) => RepaintBoundary(
  key: _boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _theme(),
    locale: const Locale('zh'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: WindowScope(
      controls: controls ?? FakeWindowControls(),
      child: Scaffold(body: child),
    ),
  ),
);

Future<void> _size(WidgetTester tester, Size size) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  // The screen the controller sits at, as the "this screen" resolution tells.
  tester.view.display.size = const Size(3024, 1964);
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

Future<void> _pumpSession(WidgetTester tester, RemoteSession session) async {
  await _size(tester, const Size(1100, 720));
  await tester.pumpWidget(_app(SessionPage(session: session)));
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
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

  testWidgets('display menu with add virtual display', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
    await tester.pumpAndSettle();
    await _save(tester, 'display-menu-add-virtual');
  }, skip: !canShoot);

  testWidgets('display menu with a virtual display and its actions', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    final id = await s.addVirtualDisplay(width: 2560, height: 1440);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await tester.tap(find.byKey(ValueKey('display-more-$id')));
    await tester.pumpAndSettle();
    await _save(tester, 'display-menu-virtual-actions');
  }, skip: !canShoot);

  testWidgets('tiled view of two displays', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await SessionDisplayViews.of(s)!.setTiled(true);
    await tester.pumpAndSettle();
    await _save(tester, 'tiled-two-displays');
  }, skip: !canShoot);

  testWidgets(
    'host settings switch',
    (tester) async {
      await TestEnv.create(initial: const AppSettings(serverAddress: 'https://example.com'));
      await _size(tester, const Size(760, 640));
      await tester.pumpWidget(
        _app(
          const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: HostSecuritySection(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The two switches for virtual displays are the last of the section.
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      await _save(tester, 'host-settings-switch');
    },
    skip: !canShoot,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('host panel with a virtual display in use', (tester) async {
    final env = await HostEnv.create(tester);
    final c = HostPanelController(
      client: env.client,
      workspace: env.workspace,
      l10n: () => lookupAppLocalizations(const Locale('zh')),
      topLeftFor: (size) => const Offset(900, 60),
    )..start();
    addTearDown(c.dispose);
    final info = env.client.simulateHostSession(controllerName: '陈晓');
    env.client.simulateHostVirtualDisplay(
      info.sessionId,
      const HostVirtualDisplay(id: 3, width: 2560, height: 1440),
    );
    await tester.pump();
    await tester.pump();
    await _size(tester, Size(420, c.size.height));
    await tester.pumpWidget(_app(HostPanelPage(controller: c)));
    await tester.pump(const Duration(milliseconds: 600));
    await _save(tester, 'host-panel-slim-virtual-display');
    c.toggleCollapsed();
    await _size(tester, Size(420, c.size.height));
    await tester.pumpWidget(_app(HostPanelPage(controller: c)));
    await tester.pump(const Duration(milliseconds: 600));
    await _save(tester, 'host-panel-virtual-display');
  }, skip: !canShoot);
}
