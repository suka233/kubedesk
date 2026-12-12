// Renders reference images of game mode in a session: the switch off, on and
// not available, the quality menu while game mode decides it, the suggestion
// on a local connection, the notice of a locked mouse, and the performance
// window. Each is drawn in light with Chinese on a Mac and in dark with English
// on Windows. It only runs when KD_SHOT_DIR names a folder to write them to,
// and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_pointer_lock.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

/// A mock session whose game mode can be made to look the way a shot needs: a
/// suggestion pending, the other computer not supporting it, native lock input,
/// and the 120 fps that a fast screen asks for.
class _ShotSession extends MockRemoteSession {
  _ShotSession({this.supported = true, this.suggested = false})
    : super(
        options: const MockOptions.test(),
        sessionId: 'shot-1',
        peerId: '482 113 906',
        peerName: '设计部的 MacBook',
        peerPlatform: DevicePlatform.macos,
      ) {
    super.gameModeState.addListener(_copy);
    _copy();
  }

  final bool supported;
  final bool suggested;
  final _own = ValueNotifier(const GameModeStatus());

  void _copy() {
    final now = super.gameModeState.value;
    _own.value = GameModeStatus(
      supported: supported,
      suggested: suggested,
      enabled: now.enabled,
      targetFps: now.targetFps,
      maxBitrateKbps: now.maxBitrateKbps,
      relativeMouseSupported: now.relativeMouseSupported,
    );
  }

  @override
  ValueListenable<GameModeStatus> get gameModeState => _own;

  @override
  int? get nativeInputHandle => 42;

  @override
  Future<void> updateGameMode(bool enabled, int fps) => super.updateGameMode(enabled, 120);
}

const _window = Size(1100, 720);

/// The two looks of every shot: language, theme and the platform of the window.
const _variants = [
  (Brightness.light, 'zh', TargetPlatform.macOS, 'light-zh'),
  (Brightness.dark, 'en', TargetPlatform.windows, 'dark-en'),
];

void main() {
  setUpAll(loadShotFonts);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/pointer-lock'),
      (call) async => true,
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/pointer-lock'),
      null,
    );
  });

  /// Opens a session page of [window] size, with the toolbar kept out when
  /// [pinned]. Game mode is turned on first when [enabled].
  Future<_ShotSession> open(
    WidgetTester tester, {
    required Brightness brightness,
    required String language,
    bool supported = true,
    bool suggested = false,
    bool enabled = false,
    bool pinned = true,
    bool tip = false,
  }) async {
    final s = _ShotSession(supported: supported, suggested: suggested);
    addTearDown(s.close);
    shotSize(tester, _window);
    await tester.pumpWidget(
      shotApp(
        WindowScope(
          controls: FakeWindowControls(),
          child: SessionPage(session: s),
        ),
        brightness: brightness,
        locale: Locale(language),
      ),
    );
    final view = SessionViewState.of(s);
    if (pinned) view.toolbarPinned = true;
    // The tip on locking the mouse is a toast: it is in the shot that is about
    // it and out of the others.
    if (!tip) view.gameLockTipShown = true;
    if (enabled) await s.setGameMode(true);
    await tester.pumpAndSettle();
    return s;
  }

  Future<void> tapIn(WidgetTester tester, Finder finder) async {
    await tester.tap(find.descendant(of: find.byType(SessionToolbar), matching: finder));
    await tester.pumpAndSettle();
  }

  /// Runs [body] with the platform of the variant, and puts it back after.
  Future<void> on(TargetPlatform platform, Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  for (final (brightness, language, platform, name) in _variants) {
    testWidgets('the switch is off ($name)', (tester) async {
      await on(platform, () async {
        await open(tester, brightness: brightness, language: language);
        await tapIn(tester, find.byKey(const ValueKey('game-mode-menu')));
        await saveShot(tester, 'game-mode-switch-off-$name');
      });
    }, skip: !canShoot);

    testWidgets('the switch is on, with the overlay and the lock ($name)', (tester) async {
      await on(platform, () async {
        final s = await open(tester, brightness: brightness, language: language, enabled: true);
        SessionViewState.of(s).gameHud = true;
        await tapIn(tester, find.byKey(const ValueKey('game-mode-menu')));
        await saveShot(tester, 'game-mode-switch-on-$name');
      });
    }, skip: !canShoot);

    testWidgets('the switch is not available ($name)', (tester) async {
      await on(platform, () async {
        await open(tester, brightness: brightness, language: language, supported: false);
        await tapIn(tester, find.byKey(const ValueKey('game-mode-menu')));
        await saveShot(tester, 'game-mode-switch-unsupported-$name');
      });
    }, skip: !canShoot);

    testWidgets('the quality menu while game mode decides ($name)', (tester) async {
      await on(platform, () async {
        await open(tester, brightness: brightness, language: language, enabled: true);
        await tapIn(tester, find.byIcon(Icons.speed_rounded));
        await saveShot(tester, 'game-mode-quality-menu-$name');
      });
    }, skip: !canShoot);

    testWidgets('the toolbar with game mode on, and the performance window ($name)', (
      tester,
    ) async {
      await on(platform, () async {
        final s = await open(tester, brightness: brightness, language: language, enabled: true);
        SessionViewState.of(s).gameHud = true;
        await tester.pumpAndSettle();
        await saveShot(tester, 'game-mode-toolbar-and-overlay-$name');
      });
    }, skip: !canShoot);

    testWidgets('the toolbar with game mode off ($name)', (tester) async {
      await on(platform, () async {
        await open(tester, brightness: brightness, language: language);
        await saveShot(tester, 'game-mode-toolbar-off-$name');
      });
    }, skip: !canShoot);

    testWidgets('the suggestion on a local connection ($name)', (tester) async {
      await on(platform, () async {
        await open(
          tester,
          brightness: brightness,
          language: language,
          suggested: true,
          pinned: false,
        );
        // The first seconds have the toolbar out whatever the pointer does.
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('game-mode-suggestion')), findsOneWidget);
        await saveShot(tester, 'game-mode-suggestion-$name');
        // Nothing is left running when the test ends.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      });
    }, skip: !canShoot);

    testWidgets('the tip on locking the mouse ($name)', (tester) async {
      await on(platform, () async {
        await open(
          tester,
          brightness: brightness,
          language: language,
          enabled: true,
          pinned: false,
          tip: true,
        );
        await saveShot(tester, 'game-mode-lock-tip-$name');
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      });
    }, skip: !canShoot);

    testWidgets('the mouse is locked ($name)', (tester) async {
      await on(platform, () async {
        final s = await open(tester, brightness: brightness, language: language, enabled: true);
        SessionViewState.of(s).gameHud = true;
        await s.lockPointer();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(s.pointerLocked.value, isTrue);
        await saveShot(tester, 'game-mode-mouse-locked-$name');
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        await saveShot(tester, 'game-mode-mouse-locked-after-$name');
        await s.unlockPointer();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'game-mode-mouse-released-$name');
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      });
    }, skip: !canShoot);
  }
}
