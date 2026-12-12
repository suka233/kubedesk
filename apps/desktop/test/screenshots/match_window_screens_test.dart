// Renders reference images of matching the window: the display menu (off, on,
// not available), the notice when it fails, the host panel and the host
// setting. It only runs when KD_SHOT_DIR names a folder to write them to, and
// needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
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
    snackBarTheme: base.snackBarTheme.copyWith(
      contentTextStyle: base.snackBarTheme.contentTextStyle?.copyWith(fontFamily: 'KdShot'),
    ),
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
    home: WindowScope(
      controls: FakeWindowControls(),
      child: Scaffold(body: child),
    ),
  ),
);

Future<void> _size(WidgetTester tester, Size size, {Size screen = const Size(1920, 1080)}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  // The monitor the controller's window is on.
  tester.view.display.size = screen;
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

MockRemoteSession _mac({
  MockOptions options = const MockOptions.test(remoteVirtualDisplays: true),
}) => MockRemoteSession(
  options: options,
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: '设计部的 MacBook',
  peerPlatform: DevicePlatform.macos,
);

Future<void> _pumpSession(
  WidgetTester tester,
  RemoteSession session, {
  Brightness brightness = Brightness.light,
}) async {
  await _size(tester, const Size(1100, 720));
  await tester.pumpWidget(_app(SessionPage(session: session), brightness: brightness));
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

/// Turns the switch of the menu. The press closes the menu; it is opened again.
Future<void> _switchOn(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('match-window-switch')));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _openDisplayMenu(tester);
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

  testWidgets('display menu, window matching off', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _save(tester, 'match-menu-off');
  }, skip: !canShoot);

  testWidgets('display menu, window matching on', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _switchOn(tester);
    await _save(tester, 'match-menu-on');
  }, skip: !canShoot);

  testWidgets('display menu, window matching on, HiDPI options', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _switchOn(tester);
    await tester.tap(find.byKey(const ValueKey('match-window-hidpi')));
    await tester.pumpAndSettle();
    await _save(tester, 'match-menu-hidpi');
  }, skip: !canShoot);

  testWidgets('display menu, window matching not available', (tester) async {
    final s = _mac(options: const MockOptions.test());
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _save(tester, 'match-menu-unavailable');
  }, skip: !canShoot);

  testWidgets('display menu, window matching on, dark', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s, brightness: Brightness.dark);
    await _openDisplayMenu(tester);
    await _switchOn(tester);
    await _save(tester, 'match-menu-on-dark');
  }, skip: !canShoot);

  testWidgets('display menu, window matching not available, dark', (tester) async {
    final s = _mac(options: const MockOptions.test());
    addTearDown(s.close);
    await _pumpSession(tester, s, brightness: Brightness.dark);
    await _openDisplayMenu(tester);
    await _save(tester, 'match-menu-unavailable-dark');
  }, skip: !canShoot);

  testWidgets('the notice when it could not be turned on', (tester) async {
    final s = _mac(
      options: const MockOptions.test(
        remoteVirtualDisplays: true,
        matchWindowFailureCode: 'virtual_display_creation_failed',
      ),
    );
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _switchOn(tester);
    // Out of the menu, as a person would be.
    await tester.tapAt(const Offset(20, 700));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await _save(tester, 'match-failure-notice');
  }, skip: !canShoot);

  testWidgets('the notice when the other computer ended it', (tester) async {
    final s = _mac();
    addTearDown(s.close);
    await _pumpSession(tester, s);
    await _openDisplayMenu(tester);
    await _switchOn(tester);
    await tester.tapAt(const Offset(20, 700));
    await tester.pumpAndSettle();
    s.simulateMatchWindowEnd();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _save(tester, 'match-ended-notice');
  }, skip: !canShoot);

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final suffix = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('host panel, window matching in use, $brightness', (tester) async {
      final env = await HostEnv.create(tester);
      final c = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(const Locale('zh')),
        topLeftFor: (size) => const Offset(900, 60),
      )..start();
      addTearDown(c.dispose);
      final info = env.client.simulateHostSession(controllerName: '陈晓');
      env.client.simulateHostMatchedDisplay(
        info.sessionId,
        const MatchedDisplay(id: 7, width: 1456, height: 940, hiDpi: true),
      );
      await tester.pump();
      await tester.pump();
      await _size(tester, Size(420, c.size.height));
      await tester.pumpWidget(_app(HostPanelPage(controller: c), brightness: brightness));
      await tester.pump(const Duration(milliseconds: 600));
      await _save(tester, 'host-panel-match-slim$suffix');
      c.toggleCollapsed();
      await _size(tester, Size(420, c.size.height));
      await tester.pumpWidget(_app(HostPanelPage(controller: c), brightness: brightness));
      await tester.pump(const Duration(milliseconds: 600));
      await _save(tester, 'host-panel-match$suffix');
    }, skip: !canShoot);
  }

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
      // The switches for virtual displays are the last of the section.
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      await _save(tester, 'host-settings-switch');
    },
    skip: !canShoot,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
