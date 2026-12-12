import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_pointer_lock.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

/// A session that does game mode. [error] and [pending] shape the answer of the
/// other computer to the next switch.
class _GameSession extends FakeRemoteSession implements SessionGameModeAccess {
  _GameSession({
    bool supported = true,
    bool suggested = false,
    bool enabled = false,
    bool relativeMouse = true,
  }) {
    gameModeState = ValueNotifier(
      GameModeStatus(
        supported: supported,
        suggested: suggested,
        enabled: enabled,
        targetFps: enabled ? 120 : 0,
        maxBitrateKbps: enabled ? 50000 : 0,
        relativeMouseSupported: relativeMouse,
      ),
    );
  }

  @override
  late final ValueNotifier<GameModeStatus> gameModeState;

  @override
  int? get nativeInputHandle => 42;

  /// What the next switch fails with.
  Object? error;

  /// When set, the next switch waits for it.
  Completer<void>? pending;

  @override
  Future<void> updateGameMode(bool enabled, int fps) async {
    log.add('game $enabled $fps');
    await pending?.future;
    final failure = error;
    if (failure != null) throw failure;
    status(enabled: enabled);
  }

  void status({bool? enabled, bool? suggested, bool? supported, bool? relativeMouse}) {
    final now = gameModeState.value;
    final on = enabled ?? now.enabled;
    gameModeState.value = GameModeStatus(
      supported: supported ?? now.supported,
      suggested: suggested ?? now.suggested,
      enabled: on,
      targetFps: on ? 120 : 0,
      maxBitrateKbps: on ? 50000 : 0,
      relativeMouseSupported: relativeMouse ?? now.relativeMouseSupported,
    );
  }
}

const _channel = MethodChannel('kubedesk/pointer-lock');
const _windows = TargetPlatformVariant({TargetPlatform.windows});
const _macos = TargetPlatformVariant({TargetPlatform.macOS});

Finder _inToolbar(Finder finder) =>
    find.descendant(of: find.byType(SessionToolbar), matching: finder);

Future<void> _openGameMenu(WidgetTester tester) async {
  await tester.tap(_inToolbar(find.byKey(const ValueKey('game-mode-menu'))));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _openQualityMenu(WidgetTester tester) async {
  await tester.tap(_inToolbar(find.byIcon(Icons.speed_rounded)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

String _tooltipOf(WidgetTester tester, Finder button) =>
    tester.widget<Tooltip>(find.descendant(of: button, matching: find.byType(Tooltip))).message!;

double _toolbarOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity)).first,
    )
    .opacity;

void main() {
  final calls = <MethodCall>[];
  Future<bool> Function()? acquire;
  late TestDefaultBinaryMessenger messenger;

  setUp(() {
    calls.clear();
    acquire = null;
    messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'lock' && acquire != null) return acquire!();
      return true;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  Future<_GameSession> open(
    WidgetTester tester,
    _GameSession session, {
    FakeWindowControls? controls,
    int? displayId,
    Size size = const Size(1000, 600),
  }) async {
    await giveFrame(tester, session);
    await pumpSession(
      tester,
      SessionPage(session: session, displayId: displayId),
      controls: controls ?? FakeWindowControls(),
      size: size,
    );
    return session;
  }

  group('the game mode switch', () {
    testWidgets('is off by default and turns game mode on with the refresh rate of the window', (
      tester,
    ) async {
      final s = await open(tester, _GameSession());
      expect(_inToolbar(find.byIcon(Icons.sports_esports_outlined)), findsOneWidget);
      expect(find.byKey(const ValueKey('game-mode-on-dot')), findsNothing);
      await _openGameMenu(tester);
      expect(find.text('Game mode'), findsOneWidget);
      expect(
        find.text('Higher frame rate and lower latency, for games.'),
        findsOneWidget,
      );
      // The performance overlay and the lock are for while it is on.
      expect(find.byKey(const ValueKey('game-mode-hud')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.log.where((l) => l.startsWith('game ')), ['game true 60']);
      // The menu stays open and says what game mode asks for.
      expect(find.text('Up to 120 fps · 50 Mbps'), findsWidgets);
      expect(find.byKey(const ValueKey('game-mode-hud')), findsOneWidget);
      expect(find.byKey(const ValueKey('game-mode-on-dot')), findsOneWidget);
      expect(_inToolbar(find.byIcon(Icons.sports_esports_rounded)), findsWidgets);
    });

    testWidgets('turns it off again', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      await _openGameMenu(tester);
      expect(find.text('Up to 120 fps · 50 Mbps'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.log.where((l) => l.startsWith('game ')), ['game false 60']);
      expect(s.gameModeState.value.enabled, isFalse);
      expect(find.byKey(const ValueKey('game-mode-hud')), findsNothing);
    });

    testWidgets('is greyed out with a reason when the other computer cannot do it', (tester) async {
      final s = await open(tester, _GameSession(supported: false));
      await _openGameMenu(tester);
      expect(
        find.text(
          'The other computer does not support game mode yet. '
          'It is usually an older version; update it to use game mode.',
        ),
        findsOneWidget,
      );
      final row = tester.widget<MenuItemButton>(find.byKey(const ValueKey('game-mode-switch')));
      expect(row.onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')), warnIfMissed: false);
      await tester.pump();
      expect(s.log.where((l) => l.startsWith('game ')), isEmpty);
    });

    testWidgets('waits for the answer, and a second press meanwhile asks nothing more', (
      tester,
    ) async {
      final s = await open(tester, _GameSession());
      s.pending = Completer<void>();
      await _openGameMenu(tester);
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      // A menu row acts on the frame after the press.
      await tester.pump();
      await tester.pump();
      final spinner = find.descendant(
        of: find.byKey(const ValueKey('game-mode-switch')),
        matching: find.byType(CircularProgressIndicator),
      );
      expect(spinner, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump();
      expect(s.log.where((l) => l.startsWith('game ')), ['game true 60']);
      s.pending!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.gameModeState.value.enabled, isTrue);
      expect(spinner, findsNothing);
    });

    testWidgets('says in plain words that the other computer refused, and when it just failed', (
      tester,
    ) async {
      final s = await open(tester, _GameSession());
      s.error = const KdError('game_mode_unsupported', 'Game mode is unavailable');
      await _openGameMenu(tester);
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('The other computer does not support game mode.'), findsOneWidget);
      expect(s.gameModeState.value.enabled, isFalse);

      s.error = StateError('link down');
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Could not turn on game mode. Try again in a moment.'), findsOneWidget);

      s
        ..error = null
        ..status(enabled: true)
        ..error = StateError('link down');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('game-mode-switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Could not turn off game mode. Try again in a moment.'), findsOneWidget);
    });
  });

  group('the quality menu', () {
    testWidgets('keeps its choices while game mode is off', (tester) async {
      final s = await open(tester, _GameSession());
      await _openQualityMenu(tester);
      expect(find.byKey(const ValueKey('quality-game-note')), findsNothing);
      await tester.tap(find.text('Speed first'));
      await tester.pump();
      expect(s.log, contains('quality speed'));
    });

    testWidgets('greys the frame rate and bitrate choices out while game mode is on', (
      tester,
    ) async {
      final s = await open(tester, _GameSession(enabled: true));
      await _openQualityMenu(tester);
      expect(find.text('Game mode is on. Picture quality is set by game mode.'), findsOneWidget);
      expect(find.text('Up to 120 fps · 50 Mbps'), findsOneWidget);
      for (final label in ['Automatic', 'Speed first', 'Balanced', 'Quality first']) {
        final row = tester.widget<MenuItemButton>(
          find.ancestor(of: find.text(label), matching: find.byType(MenuItemButton)),
        );
        expect(row.onPressed, isNull, reason: label);
      }
      expect(
        tester.widget<Slider>(find.byKey(const ValueKey('quality-custom-fps'))).onChanged,
        isNull,
      );
      expect(
        tester.widget<Slider>(find.byKey(const ValueKey('quality-custom-bitrate'))).onChanged,
        isNull,
      );
      await tester.tap(find.text('Speed first'), warnIfMissed: false);
      await tester.pump();
      expect(s.log.where((l) => l.startsWith('quality')), isEmpty);

      // The choices come back once game mode is off.
      s.status(enabled: false);
      await tester.pump();
      expect(find.byKey(const ValueKey('quality-game-note')), findsNothing);
      expect(
        tester
            .widget<MenuItemButton>(
              find.ancestor(of: find.text('Speed first'), matching: find.byType(MenuItemButton)),
            )
            .onPressed,
        isNotNull,
      );
    });
  });

  group('the suggestion on a local connection', () {
    final card = find.byKey(const ValueKey('game-mode-suggestion'));

    testWidgets('appears once, lightly, and goes by itself after a few seconds', (tester) async {
      final s = await open(tester, _GameSession(suggested: true));
      final focus = FocusManager.instance.primaryFocus;
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsOneWidget);
      expect(
        find.text(
          'You are on a direct local connection. Turn on game mode for a higher frame rate and lower latency.',
        ),
        findsOneWidget,
      );
      expect(find.text('Turn on'), findsOneWidget);
      expect(find.text('No thanks'), findsOneWidget);
      // The keyboard stays where it was: somebody may be typing or playing.
      expect(FocusManager.instance.primaryFocus, focus);

      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);

      // It is not made again in this connection.
      s
        ..status(suggested: false)
        ..status(suggested: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
    });

    testWidgets('is not shown where there is nothing to suggest', (tester) async {
      for (final session in [
        _GameSession(),
        _GameSession(suggested: true, enabled: true),
        _GameSession(suggested: true, supported: false),
      ]) {
        await open(tester, session);
        await tester.pump(const Duration(milliseconds: 300));
        expect(card, findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('"No thanks" ends it for the connection', (tester) async {
      final s = await open(tester, _GameSession(suggested: true));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('No thanks'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      expect(s.log.where((l) => l.startsWith('game ')), isEmpty);
      s
        ..status(suggested: false)
        ..status(suggested: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
    });

    testWidgets('"Turn on" turns game mode on and the suggestion goes', (tester) async {
      final s = await open(tester, _GameSession(suggested: true));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Turn on'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(s.log.where((l) => l.startsWith('game ')), ['game true 60']);
      expect(s.gameModeState.value.enabled, isTrue);
      expect(card, findsNothing);
    });

    testWidgets('a refusal after "Turn on" is told in a toast', (tester) async {
      final s = await open(tester, _GameSession(suggested: true))
        ..error = const KdError('game_mode_unsupported');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Turn on'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('The other computer does not support game mode.'), findsOneWidget);
      expect(s.gameModeState.value.enabled, isFalse);
    });

    testWidgets('stays while the pointer is on it', (tester) async {
      await open(tester, _GameSession(suggested: true));
      await tester.pump(const Duration(milliseconds: 300));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(card));
      await tester.pump(const Duration(seconds: 30));
      expect(card, findsOneWidget);
      await mouse.moveTo(const Offset(20, 300));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
    });

    testWidgets('waits for the tab to be in front, and comes back with it if it left unseen', (
      tester,
    ) async {
      final s = _GameSession(suggested: true);
      await giveFrame(tester, s);
      final tab = TabState(id: 'game', kind: TabKind.session, session: s);
      final page = SessionPage(session: s);
      final controls = FakeWindowControls();
      await pumpSession(tester, page, tab: tab, controls: controls, tabActive: false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      await pumpSession(tester, page, tab: tab, controls: controls);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsOneWidget);
      await pumpSession(tester, page, tab: tab, controls: controls, tabActive: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      await pumpSession(tester, page, tab: tab, controls: controls);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsOneWidget);
      // Seen to the end, it does not come back.
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      await pumpSession(tester, page, tab: tab, controls: controls, tabActive: false);
      await pumpSession(tester, page, tab: tab, controls: controls);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
    });

    testWidgets('is the session tab\'s, not the one of a window for a display', (tester) async {
      await open(tester, _GameSession(suggested: true), displayId: 1);
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
    });
  });

  group('locking the mouse', () {
    final button = find.byKey(const ValueKey('game-mode-lock'));

    testWidgets('has a toolbar button with the shortcut in its tooltip', (tester) async {
      await open(tester, _GameSession(enabled: true));
      expect(button, findsOneWidget);
      expect(
        _tooltipOf(tester, button),
        'Lock mouse\nShortcut: Ctrl+Alt+Shift+Z. Press it again to release.',
      );
    }, variant: _windows);

    testWidgets('shows the Mac shortcut on a Mac', (tester) async {
      await open(tester, _GameSession(enabled: true));
      expect(_tooltipOf(tester, button), contains('⌃⌥⇧Z'));
    }, variant: _macos);

    testWidgets(
      'has no button while game mode is off, or the relative mouse is not negotiated',
      (
        tester,
      ) async {
        final s = await open(tester, _GameSession());
        expect(button, findsNothing);
        s.status(enabled: true);
        await tester.pump();
        expect(button, findsOneWidget);
        s.status(relativeMouse: false);
        await tester.pump();
        expect(button, findsNothing);
      },
      variant: _windows,
    );

    testWidgets('has no button on Linux', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      expect(s.canLockPointer, isFalse);
      expect(button, findsNothing);
      await _openGameMenu(tester);
      expect(find.byKey(const ValueKey('game-mode-lock-row')), findsNothing);
    }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

    testWidgets('the button locks, and the toolbar goes away with a notice that fades', (
      tester,
    ) async {
      final s = await open(tester, _GameSession(enabled: true));
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pumpAndSettle();
      expect(_toolbarOpacity(tester), 1);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls.map((c) => c.method), ['lock']);
      expect(s.pointerLocked.value, isTrue);
      // Away, though it is pinned: the picture is all there is.
      expect(_toolbarOpacity(tester), 0);
      expect(find.byKey(const ValueKey('session-toolbar-handle')), findsNothing);
      expect(find.text('Mouse locked · press Ctrl+Alt+Shift+Z to release'), findsOneWidget);
      final fade = find.byKey(const ValueKey('pointer-lock-notice-fade'));
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
      expect(s.pointerLocked.value, isTrue);
    }, variant: _windows);

    testWidgets('letting go gives the toolbar back and says so lightly', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pumpAndSettle();
      await s.lockPointer();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await s.unlockPointer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_toolbarOpacity(tester), 1);
      expect(find.text('Mouse released'), findsOneWidget);
      final fade = find.byKey(const ValueKey('pointer-lock-notice-fade'));
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
    }, variant: _windows);

    testWidgets('a release that comes with the window losing the keyboard is not announced', (
      tester,
    ) async {
      final controls = FakeWindowControls();
      final s = await open(tester, _GameSession(enabled: true), controls: controls);
      await s.lockPointer();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      controls.focusedValue.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.pointerLocked.value, isFalse);
      final fade = find.byKey(const ValueKey('pointer-lock-notice-fade'));
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
    }, variant: _windows);

    testWidgets('the menu row closes the menu first, then locks', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      await _openGameMenu(tester);
      expect(find.byKey(const ValueKey('game-mode-lock-row')), findsOneWidget);
      expect(find.text('Ctrl+Alt+Shift+Z'), findsOneWidget);
      var menuOpenAtLock = true;
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls.add(call);
        if (call.method == 'lock') {
          menuOpenAtLock = find.byKey(const ValueKey('game-mode-lock-row')).evaluate().isNotEmpty;
        }
        return true;
      });
      await tester.tap(find.byKey(const ValueKey('game-mode-lock-row')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls.map((c) => c.method), ['lock']);
      expect(menuOpenAtLock, isFalse);
      expect(s.pointerLocked.value, isTrue);
    }, variant: _windows);

    testWidgets('a menu that was open before does not trip the toolbar going away', (
      tester,
    ) async {
      final s = await open(tester, _GameSession(enabled: true));
      await _openGameMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await s.lockPointer();
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(s.pointerLocked.value, isTrue);
      await s.unlockPointer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    }, variant: _windows);

    testWidgets('a lock that did not work is told in a toast', (tester) async {
      acquire = () async => false;
      final s = await open(tester, _GameSession(enabled: true));
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.pointerLocked.value, isFalse);
      expect(
        find.text(
          'Could not lock the mouse. Make sure the picture can be controlled and this window is in front.',
        ),
        findsOneWidget,
      );
    }, variant: _windows);

    testWidgets('is off while the session is view only', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      await s.setViewOnly(true);
      await tester.pump();
      expect(tester.widget<KdIconButton>(button).onPressed, isNull);
      expect(_tooltipOf(tester, button), contains('Turn off view only to lock the mouse.'));
      await _openGameMenu(tester);
      expect(
        tester.widget<MenuItemButton>(find.byKey(const ValueKey('game-mode-lock-row'))).onPressed,
        isNull,
      );
    }, variant: _windows);
  });

  group('the tip on locking the mouse', () {
    testWidgets('is told once after game mode comes on', (tester) async {
      final s = await open(tester, _GameSession());
      s.status(enabled: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      const tip = 'Press Ctrl+Alt+Shift+Z to lock the mouse (good for first-person games)';
      expect(find.text(tip), findsOneWidget);
      expect(SessionViewState.of(s).gameLockTipShown, isTrue);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text(tip), findsNothing);
      s
        ..status(enabled: false)
        ..status(enabled: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(tip), findsNothing);
    }, variant: _windows);

    testWidgets('uses the Mac shortcut on a Mac', (tester) async {
      final s = await open(tester, _GameSession());
      s.status(enabled: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('Press ⌃⌥⇧Z to lock the mouse (good for first-person games)'),
        findsOneWidget,
      );
    }, variant: _macos);

    testWidgets(
      'is not told where the mouse cannot be locked',
      (tester) async {
        final s = await open(tester, _GameSession());
        s.status(enabled: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('lock the mouse'), findsNothing);
        expect(SessionViewState.of(s).gameLockTipShown, isFalse);
      },
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );

    testWidgets('waits for the window that has the keyboard', (tester) async {
      final controls = FakeWindowControls()..focusedValue.value = false;
      final s = await open(tester, _GameSession(), controls: controls);
      s.status(enabled: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('lock the mouse'), findsNothing);
      expect(SessionViewState.of(s).gameLockTipShown, isFalse);
    }, variant: _windows);
  });

  group('the performance overlay', () {
    final hud = find.byKey(const ValueKey('game-mode-hud-window'));

    testWidgets('is off by default, even while game mode is on', (tester) async {
      await open(tester, _GameSession(enabled: true));
      expect(hud, findsNothing);
    });

    testWidgets('is switched on in the game mode menu and shows the numbers', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      s.emitStats(const SessionStats(fps: 118.4, bitrateKbps: 48230, rttMs: 7));
      await _openGameMenu(tester);
      await tester.tap(find.byKey(const ValueKey('game-mode-hud')));
      await tester.pump();
      await tester.pump();
      expect(SessionViewState.of(s).gameHud, isTrue);
      expect(hud, findsOneWidget);
      expect(find.text('118 FPS'), findsOneWidget);
      expect(find.text('7 ms'), findsOneWidget);
      expect(find.text('48.2 Mbps'), findsOneWidget);
      // The numbers follow the statistics.
      s.emitStats(const SessionStats(fps: 90, bitrateKbps: 30000, rttMs: 12));
      await tester.pump();
      expect(find.text('90 FPS'), findsOneWidget);
      expect(find.text('30.0 Mbps'), findsOneWidget);
    });

    testWidgets('lets the pointer through to the picture', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      SessionViewState.of(s).gameHud = true;
      await tester.pump();
      expect(hud, findsOneWidget);
      final ignoring = tester.widget<IgnorePointer>(
        find.ancestor(of: hud, matching: find.byType(IgnorePointer)).first,
      );
      expect(ignoring.ignoring, isTrue);
      // A click on it lands on the picture behind.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(hud));
      addTearDown(mouse.removePointer);
      s.log.clear();
      await mouse.down(tester.getCenter(hud));
      await mouse.up();
      expect(s.log, contains('button left down'));
    });

    testWidgets('goes with game mode, and is there again when it is back on', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      SessionViewState.of(s).gameHud = true;
      await tester.pump();
      expect(hud, findsOneWidget);
      s.status(enabled: false);
      await tester.pump();
      expect(hud, findsNothing);
      s.status(enabled: true);
      await tester.pump();
      expect(hud, findsOneWidget);
    });

    testWidgets('stays while the mouse is locked', (tester) async {
      final s = await open(tester, _GameSession(enabled: true));
      SessionViewState.of(s).gameHud = true;
      await s.lockPointer();
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.pointerLocked.value, isTrue);
      expect(hud, findsOneWidget);
    }, variant: _windows);

    testWidgets('is in the window of a display too', (tester) async {
      final s = await open(tester, _GameSession(enabled: true), displayId: 1);
      SessionViewState.of(s).gameHud = true;
      await tester.pump();
      expect(hud, findsOneWidget);
    });
  });

  testWidgets('everything of game mode fits a narrow window', (tester) async {
    final s = _GameSession(suggested: true, enabled: true);
    SessionViewState.of(s)
      ..gameHud = true
      ..gameSuggestionDone = false;
    await open(tester, s, size: const Size(420, 640));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('game-mode-suggestion')), findsNothing);
    s.status(enabled: false);
    await tester.pump();
    s.status(suggested: true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('game-mode-suggestion')), findsOneWidget);
    expect(tester.takeException(), isNull);
    s.status(enabled: true);
    await tester.pump();
    await _openGameMenu(tester);
    expect(find.byKey(const ValueKey('game-mode-lock-row')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await s.lockPointer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('pointer-lock-notice')), findsOneWidget);
    expect(find.byKey(const ValueKey('game-mode-hud-window')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: _windows);

  testWidgets('the page works with a session that knows nothing of game mode', (tester) async {
    final s = FakeRemoteSession();
    await giveFrame(tester, s);
    await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
    await _openGameMenu(tester);
    expect(
      find.text(
        'The other computer does not support game mode yet. '
        'It is usually an older version; update it to use game mode.',
      ),
      findsOneWidget,
    );
  });
}
