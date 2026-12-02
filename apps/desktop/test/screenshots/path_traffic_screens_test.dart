// Renders reference images of how the connection is told on the controller (the
// status pill under the toolbar and the table of the info menu) and on the host
// (the card and the always-on-top panel): the kind of path and the traffic of
// the session. It only runs when KD_SHOT_DIR names a folder to write them to,
// and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/host/_host_harness.dart';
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
        home: WindowScope(
          controls: FakeWindowControls(),
          child: Scaffold(body: child),
        ),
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

/// What the figures of a session have grown to after a while of work: the
/// mock only starts counting.
const _sentSoFar = 12897484;
const _receivedSoFar = 1331439862;

/// The mock session with the traffic of one that has been running for a while.
class _BusySession extends MockRemoteSession {
  _BusySession()
    : super(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'shot-1',
        peerId: '482 113 906',
        peerName: '设计部的 MacBook',
        peerPlatform: DevicePlatform.macos,
      );

  SessionStats _grown(SessionStats s) => SessionStats(
    fps: 60,
    bitrateKbps: s.bitrateKbps,
    rttMs: s.rttMs,
    path: s.path,
    directRoute: s.directRoute,
    bytesSent: s.bytesSent + _sentSoFar,
    bytesReceived: s.bytesReceived + _receivedSoFar,
    codec: s.codec,
    decodeMs: s.decodeMs,
  );

  @override
  SessionStats get currentStats => _grown(super.currentStats);

  @override
  Stream<SessionStats> get stats => super.stats.map(_grown);
}

/// The host side with the traffic of a session that has been running a while.
class _BusyHost extends HostSpyClient {
  _BusyHost()
    : super(
        options: const MockOptions.test(
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );

  HostSessionInfo _grown(HostSessionInfo s) => s.withTraffic(
    path: s.path,
    directRoute: s.directRoute,
    bytesSent: _receivedSoFar,
    bytesReceived: _sentSoFar,
  );

  @override
  List<HostSessionInfo> get currentHostSessions => [
    for (final s in super.currentHostSessions) _grown(s),
  ];

  @override
  Stream<List<HostSessionInfo>> get hostSessions =>
      super.hostSessions.map((all) => [for (final s in all) _grown(s)]);
}

const _window = Size(900, 560);

/// The three paths of the controller that the images show.
enum _Path { lan, overlay, relay }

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

  for (final (path, brightness, language, name) in const [
    (_Path.lan, Brightness.light, 'zh', 'controller-lan-light-zh'),
    (_Path.overlay, Brightness.light, 'zh', 'controller-overlay-light-zh'),
    (_Path.relay, Brightness.light, 'zh', 'controller-relay-light-zh'),
    (_Path.overlay, Brightness.dark, 'en', 'controller-overlay-dark-en'),
    (_Path.lan, Brightness.light, 'en', 'controller-lan-light-en'),
  ]) {
    testWidgets('controller: pill and info menu ($name)', (tester) async {
      final s = _BusySession();
      addTearDown(s.close);
      switch (path) {
        case _Path.lan:
          break;
        case _Path.overlay:
          s.simulateStatsOverlay();
        case _Path.relay:
          s.simulateStatsDegrade(webSocket: false);
      }
      await _size(tester, _window);
      await tester.pumpWidget(
        _app(
          SessionPage(session: s),
          brightness: brightness,
          language: language,
        ),
      );
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.info_outline_rounded));
      await tester.pumpAndSettle();
      await _save(tester, name);
    }, skip: !canShoot);
  }

  testWidgets('controller: the statistics on the picture (light, en)', (tester) async {
    final s = _BusySession();
    addTearDown(s.close);
    s.simulateStatsDegrade();
    await _size(tester, _window);
    await tester.pumpWidget(
      _app(
        SessionPage(session: s),
        brightness: Brightness.light,
        language: 'en',
      ),
    );
    final view = SessionViewState.of(s)
      ..toolbarPinned = true
      ..statsOverlay = true;
    expect(view.statsOverlay, isTrue);
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    await _save(tester, 'controller-stats-overlay-relay-light-en');
  }, skip: !canShoot);

  for (final (brightness, language, name) in const [
    (Brightness.light, 'zh', 'host-panel-light-zh'),
    (Brightness.dark, 'en', 'host-panel-dark-en'),
  ]) {
    testWidgets('host: the always-on-top panel ($name)', (tester) async {
      final env = await HostEnv.create(tester, spy: _BusyHost());
      final c = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(Locale(language)),
        topLeftFor: (size) => const Offset(900, 60),
      )..start();
      addTearDown(c.dispose);
      env.client.simulateHostSession(
        controllerName: language == 'zh' ? '陈晓的 MacBook' : "Alex's MacBook",
        controllerPlatform: DevicePlatform.macos,
        directRoute: DirectRoute.overlay,
      );
      await tester.pump();
      await tester.pump();
      c.toggleCollapsed();
      await _size(tester, Size(HostPanelController.width, c.size.height));
      await tester.pumpWidget(
        _app(
          HostPanelPage(controller: c),
          brightness: brightness,
          language: language,
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await _save(tester, name);
    }, skip: !canShoot);
  }

  testWidgets('host: the card in the main window (light, zh)', (tester) async {
    final env = await HostEnv.create(tester, spy: _BusyHost());
    await _size(tester, const Size(520, 330));
    env.client.simulateHostSession(
      controllerName: '陈晓的 MacBook',
      controllerPlatform: DevicePlatform.macos,
    );
    await tester.pumpWidget(
      _app(
        const Padding(padding: EdgeInsets.all(16), child: HostSessionsCard(gap: 0)),
        brightness: Brightness.light,
        language: 'zh',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await _save(tester, 'host-card-light-zh');
  }, skip: !canShoot);
}
