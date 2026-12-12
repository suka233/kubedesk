import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';

/// A mock Mac that records what the controller asked for.
class _MacSession extends MockRemoteSession {
  _MacSession({
    super.options = const MockOptions.test(remoteVirtualDisplays: true),
    super.peerId = 'office-mac',
  }) : super(
         sessionId: 'mac-1',
         peerName: 'Office Mac',
         peerPlatform: DevicePlatform.macos,
       );

  final started = <MatchWindowSize>[];
  final resized = <MatchWindowSize>[];
  final subscriptions = <List<int>>[];
  int ended = 0;

  /// Makes the next resizes fail.
  KdError? resizeError;

  /// What the other computer says it made of the request, where that is not
  /// what was asked for.
  MatchedDisplay? actual;

  @override
  MatchWindowState get matchWindowState {
    final state = super.matchWindowState;
    final shown = actual;
    if (shown == null || state.display == null) return state;
    return MatchWindowState(
      supported: state.supported,
      multiDisplay: state.multiDisplay,
      available: state.available,
      display: shown,
      unavailableCode: state.unavailableCode,
      failureCode: state.failureCode,
    );
  }

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) {
    started.add(size);
    return super.startMatchWindow(size);
  }

  @override
  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size) {
    resized.add(size);
    final error = resizeError;
    if (error != null) return Future.error(error);
    return super.resizeMatchWindow(size);
  }

  @override
  Future<void> subscribeDisplays(List<int> displayIds) {
    subscriptions.add(List.of(displayIds));
    return super.subscribeDisplays(displayIds);
  }

  @override
  Future<void> endMatchWindow() {
    ended++;
    return super.endMatchWindow();
  }
}

/// The window in physical pixels, and the scaling and screen it is on.
Future<void> _window(
  WidgetTester tester, {
  Size? size,
  double? ratio,
  Size? screen,
}) async {
  if (ratio != null) tester.view.devicePixelRatio = ratio;
  if (size != null) tester.view.physicalSize = size;
  if (screen != null) tester.view.display.size = screen;
  await tester.pump();
  await tester.pump();
}

Future<(_MacSession, FakeWindowControls)> _pumpMac(
  WidgetTester tester, {
  _MacSession? session,
  Size size = const Size(1000, 600),
  double ratio = 1,
  Size screen = const Size(1920, 1080),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = session ?? _MacSession();
  addTearDown(s.close);
  final controls = FakeWindowControls();
  tester.view.display.size = screen;
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: controls,
    size: size,
    brightness: brightness,
    locale: locale,
  );
  // The toolbar stays out for the length of the test.
  SessionViewState.of(s).toolbarPinned = true;
  await _window(tester, size: size, ratio: ratio);
  return (s, controls);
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

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Turns the switch of the display menu, and lets the request finish. The
/// press closes the menu, so that nothing is pressed twice; it is opened again
/// for whatever the test looks at next.
Future<void> _toggle(WidgetTester tester) async {
  await _openDisplayMenu(tester);
  await tester.tap(find.byKey(_switch));
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.byKey(_switch), findsNothing, reason: 'the press closed the menu');
  await _openDisplayMenu(tester);
}

/// Presses the switch of the open menu to turn the match off, and lets the
/// first picture of the desktop that came back arrive, as it does. The press
/// closes the menu; it is opened again for what the test looks at next.
Future<void> _toggleOff(WidgetTester tester, _MacSession s) async {
  await tester.tap(find.byKey(_switch));
  await _settle(tester);
  s.debugRenderFrame();
  await tester.pump(const Duration(milliseconds: 400));
  await _openDisplayMenu(tester);
}

/// Closes the menu with a click outside it, which closes it and does nothing
/// else.
Future<void> _closeMenu(WidgetTester tester) async {
  if (find.byKey(_switch).evaluate().isEmpty) return;
  await tester.tapAt(const Offset(5, 590));
  await tester.pumpAndSettle();
}

const _switch = ValueKey('match-window-switch');

bool _enabled(WidgetTester tester, Finder finder) => switch (tester.widget(finder)) {
  final MenuItemButton item => item.onPressed != null,
  final SubmenuButton menu => menu.menuChildren.isNotEmpty,
  final other => throw StateError('not a menu entry: $other'),
};

String _subtitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('match-window-subtitle'))).data!;

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  group('the size that is asked for', () {
    MatchWindowSize? sizeOf(
      double width,
      double height, {
      double ratio = 1,
      Size screen = const Size(1920, 1080),
      MatchHiDpi hiDpi = MatchHiDpi.auto,
    }) => matchWindowSizeFor(
      MatchArea(size: Size(width, height), pixelRatio: ratio, screen: screen),
      hiDpi,
    );

    test('is the area in physical pixels, and goes with the screen as the limit', () {
      final size = sizeOf(1000, 600, ratio: 1.5, screen: const Size(2560, 1440))!;
      expect((size.width, size.height), (1500, 900));
      expect((size.maxWidth, size.maxHeight), (2560, 1440));
    });

    test('goes down to the even number', () {
      expect(sizeOf(1001, 601)!.width, 1000);
      expect(sizeOf(1001, 601)!.height, 600);
      // 970.6666… x 1.5 is a whole 1456 for the machine that multiplied it.
      final size = sizeOf(970.6666666666666, 626.6666666666666, ratio: 1.5)!;
      expect((size.width, size.height), (1456, 940));
      final odd = sizeOf(1001, 601, ratio: 1.5)!;
      expect((odd.width, odd.height), (1500, 900));
    });

    test('never goes below 320x180, however small the window is', () {
      final size = sizeOf(200, 100)!;
      expect((size.width, size.height), (320, 180));
      final narrow = sizeOf(200, 900)!;
      expect((narrow.width, narrow.height), (320, 900));
    });

    test('never goes above the screen the window is on', () {
      final size = sizeOf(3000, 2000, screen: const Size(1920, 1080))!;
      expect((size.width, size.height), (1920, 1080));
      expect((size.maxWidth, size.maxHeight), (1920, 1080));
      // A screen that is odd gives the even number below it.
      final odd = sizeOf(3000, 2000, screen: const Size(1365, 767))!;
      expect((odd.width, odd.height), (1364, 766));
    });

    test('has HiDPI on from 175% scaling when it is left to the app', () {
      expect(sizeOf(1000, 600, ratio: 1.5)!.hiDpi, isFalse);
      expect(sizeOf(1000, 600, ratio: 1.75)!.hiDpi, isTrue);
      expect(sizeOf(1000, 600, ratio: 2)!.hiDpi, isTrue);
      expect(sizeOf(1000, 600, ratio: 2, hiDpi: MatchHiDpi.off)!.hiDpi, isFalse);
      expect(sizeOf(1000, 600, ratio: 1, hiDpi: MatchHiDpi.on)!.hiDpi, isTrue);
    });

    test('is nothing while the window has no area', () {
      expect(sizeOf(0, 0), isNull);
    });
  });

  group('the entry in the display menu', () {
    testWidgets('is not there when the other computer cannot do it', (tester) async {
      await _pumpMac(
        tester,
        session: _MacSession(options: const MockOptions.test(matchWindowSupported: false)),
      );
      await _openDisplayMenu(tester);
      expect(find.byKey(_switch), findsNothing);
      expect(find.byKey(const ValueKey('match-window-hidpi')), findsNothing);
      // The rest of the menu is as it was.
      expect(find.byKey(const ValueKey('display-item-1')), findsOneWidget);
    });

    testWidgets('is there, off, and says what it does', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _openDisplayMenu(tester);
      expect(find.text('Match window size'), findsOneWidget);
      expect(
        _subtitle(tester),
        "The other screen follows this window's size, so there are no black bars",
      );
      expect(_enabled(tester, find.byKey(_switch)), isTrue);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(find.text('HiDPI: Auto'), findsOneWidget);
      expect(s.started, isEmpty);
    });

    testWidgets('is greyed out when the other computer has not allowed it, with the reason', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(
        tester,
        session: _MacSession(options: const MockOptions.test()),
      );
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_switch)), isFalse);
      expect(
        _subtitle(tester),
        'Unavailable: the other computer has not allowed virtual displays '
        '(turn it on in its Settings › Host security)',
      );
      await tester.tap(find.byKey(_switch), warnIfMissed: false);
      await _settle(tester);
      expect(s.started, isEmpty);
    });

    for (final (code, text) in [
      ('virtual_display_occupied', 'another connection is using it'),
      (
        'virtual_display_accessibility_denied',
        'the other computer has not given the app Accessibility permission, so it cannot move '
            'windows; allow it in System Settings there',
      ),
    ]) {
      testWidgets('says why it cannot be used: $code', (tester) async {
        await _pumpMac(
          tester,
          session: _MacSession(
            options: MockOptions.test(remoteVirtualDisplays: true, matchWindowFailureCode: code),
          ),
        );
        await _openDisplayMenu(tester);
        expect(_enabled(tester, find.byKey(_switch)), isFalse);
        expect(_subtitle(tester), 'Unavailable: $text');
      });
    }

    testWidgets('reads in Chinese and dark', (tester) async {
      await _pumpMac(
        tester,
        session: _MacSession(options: const MockOptions.test()),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await _openDisplayMenu(tester);
      expect(find.text('画面匹配窗口'), findsOneWidget);
      // The remote app below it says the same reason in its own row.
      expect(
        find.descendant(
          of: find.byKey(_switch),
          matching: find.textContaining('不可用：对方没有允许使用虚拟显示器'),
        ),
        findsOneWidget,
      );
      expect(find.text('HiDPI：自动'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('turning it on', () {
    testWidgets('asks for the size of the area in physical pixels, and shows the size it got', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(
        tester,
        size: const Size(1500, 900),
        ratio: 1.5,
        screen: const Size(2560, 1440),
      );
      await _toggle(tester);
      final size = s.started.single;
      expect((size.width, size.height), (1000 * 1.5, 600 * 1.5));
      expect((size.maxWidth, size.maxHeight), (2560, 1440));
      expect(size.hiDpi, isFalse);
      expect(s.matchWindowState.display?.width, 1500);
      expect(find.byType(Switch), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(_subtitle(tester), '1500×900');
    });

    testWidgets('goes down to even numbers, up to the lowest size and no higher than the screen', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester, size: const Size(1001, 601));
      await _toggle(tester);
      expect((s.started.single.width, s.started.single.height), (1000, 600));
      await _closeMenu(tester);
      await _window(tester, size: const Size(200, 100));
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester);
      expect((s.resized.last.width, s.resized.last.height), (320, 180));
      await _window(tester, size: const Size(3000, 2000));
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester);
      expect((s.resized.last.width, s.resized.last.height), (1920, 1080));
      expect((s.resized.last.maxWidth, s.resized.last.maxHeight), (1920, 1080));
    });

    testWidgets('has HiDPI on for a screen scaled 175% or more, and off below', (tester) async {
      final (s, _) = await _pumpMac(tester, size: const Size(1750, 1050), ratio: 1.75);
      await _toggle(tester);
      expect(s.started.single.hiDpi, isTrue);
      expect(_subtitle(tester), '1750×1050 · HiDPI');

      final (low, _) = await _pumpMac(
        tester,
        session: _MacSession(peerId: 'other-mac'),
        size: const Size(1500, 900),
        ratio: 1.5,
      );
      await _toggle(tester);
      expect(low.started.single.hiDpi, isFalse);
    });

    testWidgets('has HiDPI as chosen, and a change of it asks again at once', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi-on')));
      await tester.pumpAndSettle();
      expect(s.resized.single.hiDpi, isTrue);
      expect((s.resized.single.width, s.resized.single.height), (1000, 600));
      await _openDisplayMenu(tester);
      expect(find.text('HiDPI: On'), findsOneWidget);
    });

    testWidgets('the picture fits the window, whatever the scale mode was, and the mode waits', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      SessionViewState.of(s).scaleMode = VideoScaleMode.original;
      await _settle(tester);
      expect(
        tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).scaleMode,
        VideoScaleMode.original,
      );
      await _toggle(tester);
      await _closeMenu(tester);
      expect(
        tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).scaleMode,
        VideoScaleMode.fit,
      );
      // The mode is the session's own, and comes back.
      expect(SessionViewState.of(s).scaleMode, VideoScaleMode.original);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      await _closeMenu(tester);
      expect(
        tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).scaleMode,
        VideoScaleMode.original,
      );
    });
  });

  group('following the window', () {
    testWidgets('asks once, after the window has been still for 400 ms', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      for (final width in [980.0, 940.0, 900.0, 860.0]) {
        await _window(tester, size: Size(width, 600));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _window(tester, size: const Size(820, 600));
      await tester.pump(const Duration(milliseconds: 399));
      expect(s.resized, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      await _settle(tester);
      expect(s.resized, hasLength(1));
      expect((s.resized.single.width, s.resized.single.height), (820, 600));
      expect(s.matchWindowState.display?.width, 820);
      // Nothing more comes of it.
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, hasLength(1));
    });

    testWidgets('does not ask again for the size it asked for already', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(milliseconds: 100));
      await _window(tester, size: const Size(1000, 600));
      await tester.pump(const Duration(seconds: 1));
      expect(s.resized, isEmpty);
    });

    testWidgets('full screen, and another monitor, take the same pause', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      // Full screen: the window fills the monitor, which is scaled 150%.
      controls.fullscreenValue.value = true;
      await _window(
        tester,
        size: const Size(2880, 1620),
        ratio: 1.5,
        screen: const Size(2880, 1620),
      );
      await tester.pump(const Duration(milliseconds: 300));
      // The window goes on to another monitor before the pause is over.
      await _window(tester, size: const Size(3840, 2160), ratio: 2, screen: const Size(3840, 2160));
      await tester.pump(const Duration(milliseconds: 300));
      expect(s.resized, isEmpty);
      await tester.pump(const Duration(milliseconds: 150));
      await _settle(tester);
      final size = s.resized.single;
      expect((size.width, size.height), (3840, 2160));
      expect((size.maxWidth, size.maxHeight), (3840, 2160));
      expect(size.hiDpi, isTrue);
    });

    testWidgets('does not chase a size the other computer made of its own', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      // The other computer had to take another mode than the one asked for.
      s.actual = const MatchedDisplay(id: 9, width: 998, height: 598, hiDpi: false);
      // The window moves a pixel and ends up wanting what it wanted.
      await _window(tester, size: const Size(1001, 601));
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
      expect(s.started, hasLength(1));
      // It is shown as it is.
      await _openDisplayMenu(tester);
      expect(_subtitle(tester), '998×598');
    });

    testWidgets('turning it off drops a request that has not gone out', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      await _window(tester, size: const Size(800, 600));
      await tester.pump(const Duration(milliseconds: 200));
      // What the switch does (a menu does not stay open over a window that
      // changes, and opening one takes longer than the pause).
      await SessionMatchWindow.of(s)!.setOn(false);
      await _settle(tester);
      expect(s.ended, 1);
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
      expect(s.matchWindowState.enabled, isFalse);
      // No notice either: the user did it.
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the end of the session drops a request that has not gone out', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      await _window(tester, size: const Size(800, 600));
      await tester.pump(const Duration(milliseconds: 200));
      await s.close();
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a request that failed is told, and the screen keeps its size', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      s.resizeError = const KdError('virtual_display_creation_failed');
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester);
      expect(s.resized, hasLength(1));
      expect(
        find.text(
          'Window matching could not follow the window size: '
          'the other computer could not create the screen; try again in a moment. '
          'The picture keeps its last size and tries again when the window changes.',
        ),
        findsOneWidget,
      );
      expect(s.matchWindowState.enabled, isTrue);
      // The next change asks again.
      s.resizeError = null;
      await tester.pump(const Duration(seconds: 4));
      await _window(tester, size: const Size(800, 600));
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester);
      expect(s.resized, hasLength(2));
      expect(s.matchWindowState.display?.width, 800);
    });
  });

  group('while it is on', () {
    Finder item(int id) => find.byKey(ValueKey('display-item-$id'));

    testWidgets('the other displays, windows, the tiled view and a new virtual display work', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      for (final key in [
        'display-item-1',
        'display-item-2',
        'display-item-$matched',
        'display-menu-tiled',
        'display-add-virtual',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
        expect(_enabled(tester, find.byKey(ValueKey(key))), isTrue, reason: key);
      }
      // Nothing is said to wait for the switch.
      expect(find.text('Turn off “Match window size” first'), findsNothing);
      // The screen of the match is in the list like the others, and says what it is.
      expect(
        find.descendant(of: item(matched), matching: find.text('Window match display')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: item(matched), matching: find.text('Window match')),
        findsOneWidget,
      );
      expect(find.byKey(ValueKey('display-more-$matched')), findsOneWidget);
      // The picture is the match: it is the one that is ticked, and the scale mode waits.
      expect(
        find.descendant(of: item(matched), matching: find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );
      expect(
        find.byTooltip('While the window is matched, the picture always fits the window'),
        findsOneWidget,
      );
    });

    testWidgets('the screen of the match cannot be removed, a virtual display can', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await s.addVirtualDisplay(width: 1280, height: 720);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      final added = s.currentDisplays.firstWhere((d) => d.kind == RemoteDisplayKind.remoteVirtual);
      await tester.tap(find.byKey(ValueKey('display-more-$matched')));
      await tester.pumpAndSettle();
      expect(find.text('Open in new window'), findsOneWidget);
      expect(find.text('Remove virtual display'), findsNothing);
      // Only the menu of the display goes; the list is still open.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('display-more-${added.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Remove virtual display'), findsOneWidget);
    });

    testWidgets('choosing another display shows it, and the screen keeps its size', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      expect(s.subscribedDisplayIds, [matched]);
      await tester.tap(item(2));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
      expect(s.subscribedDisplayIds, [2]);
      // The screen of the match is still there, and the switch is on.
      expect(s.matchWindowState.enabled, isTrue);
      expect(s.ended, 0);
      await _openDisplayMenu(tester);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(_subtitle(tester), 'Following paused while another display is shown (1000×600)');
      // The scale mode is the viewer's again.
      expect(
        find.byTooltip('While the window is matched, the picture always fits the window'),
        findsNothing,
      );
      await _closeMenu(tester);
      // Whatever the window does, nothing is asked.
      for (final width in [900.0, 700.0, 1100.0]) {
        await _window(tester, size: Size(width, 600));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(s.resized, isEmpty);
      // Back on the screen of the match: it follows the window again, once.
      await _window(tester, size: const Size(800, 600));
      await _openDisplayMenu(tester);
      await tester.tap(item(matched));
      await _settle(tester);
      expect(s.subscribedDisplayIds, [matched]);
      await tester.pump(const Duration(milliseconds: 399));
      expect(s.resized, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      await _settle(tester);
      expect((s.resized.single.width, s.resized.single.height), (800, 600));
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, hasLength(1));
    });

    testWidgets('tiled, the screen keeps its size and says so; on its own again it follows once', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      expect(SessionDisplayViews.of(s)!.tiled, isTrue);
      expect(s.subscribedDisplayIds, [1, 2, matched]);
      await _openDisplayMenu(tester);
      expect(_subtitle(tester), 'Following paused while tiled (1000×600)');
      // The switch stays on.
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(_enabled(tester, find.byKey(_switch)), isTrue);
      await _closeMenu(tester);
      expect(s.ended, 0);

      // However the window changes and however long it takes: nothing is asked.
      for (final width in [900.0, 700.0, 1100.0, 800.0]) {
        await _window(tester, size: Size(width, 600));
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(seconds: 5));
      expect(s.resized, isEmpty);
      expect(s.started, hasLength(1));
      expect(s.matchWindowState.display?.width, 1000);

      // Back to one display: the window as it is now is asked for, once, after
      // the same pause as ever.
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await _settle(tester);
      expect(SessionDisplayViews.of(s)!.tiled, isFalse);
      expect(s.subscribedDisplayIds, [matched]);
      await tester.pump(const Duration(milliseconds: 399));
      expect(s.resized, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      await _settle(tester);
      expect((s.resized.single.width, s.resized.single.height), (800, 600));
      await tester.pump(const Duration(seconds: 3));
      expect(s.resized, hasLength(1));
      await _openDisplayMenu(tester);
      expect(_subtitle(tester), '800×600');
    });

    testWidgets('coming back asks for nothing when the window is as it was', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(seconds: 1));
      await _window(tester, size: const Size(1000, 600));
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
    });

    testWidgets('a change of the window before the pause was over does not go out while tiled', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(milliseconds: 200));
      // The tiled view comes before the request would have gone out.
      await SessionDisplayViews.of(s)!.setTiled(true);
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
    });

    testWidgets('the HiDPI choice made while tiled is asked for when it follows again', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await SessionMatchWindow.of(s)!.setHiDpi(MatchHiDpi.on);
      await _settle(tester);
      expect(s.resized, isEmpty);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 450));
      await _settle(tester);
      expect(s.resized.single.hiDpi, isTrue);
    });

    testWidgets('turned on while tiled, it is up at the window size and waits to be on its own', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await SessionDisplayViews.of(s)!.setTiled(true);
      await _settle(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      expect((s.started.single.width, s.started.single.height), (1000, 600));
      // The screen is one of the tiles.
      expect(s.subscribedDisplayIds, [1, 2, matched]);
      expect(_subtitle(tester), 'Following paused while tiled (1000×600)');
      await _closeMenu(tester);
      await _window(tester, size: const Size(800, 600));
      await tester.pump(const Duration(seconds: 2));
      expect(s.resized, isEmpty);
      // On its own it shows, because that is what it was turned on for.
      await SessionDisplayViews.of(s)!.setTiled(false);
      await _settle(tester);
      expect(s.subscribedDisplayIds, [matched]);
      await tester.pump(const Duration(milliseconds: 450));
      await _settle(tester);
      expect((s.resized.single.width, s.resized.single.height), (800, 600));
    });

    testWidgets('switching it off while tiled leaves the tiled view as it is', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await _openDisplayMenu(tester);
      await _toggleOff(tester, s);
      expect(s.ended, 1);
      expect(SessionDisplayViews.of(s)!.tiled, isTrue);
      expect(s.subscribedDisplayIds, [1, 2]);
      expect(s.resized, isEmpty);
    });

    testWidgets('a window for another display opens, and the tab goes on following the window', (
      tester,
    ) async {
      final (s, controls) = await _pumpMac(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      await tester.tap(find.byKey(const ValueKey('display-more-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(controls.displayWindows.single.$2, 2);
      // The tab keeps the screen of the match; the window has the other.
      expect(s.subscribedDisplayIds, [matched, 2]);
      expect(SessionMatchWindow.of(s)!.following, isTrue);
      await _window(tester, size: const Size(800, 600));
      await tester.pump(const Duration(milliseconds: 500));
      await _settle(tester);
      expect((s.resized.single.width, s.resized.single.height), (800, 600));
    });

    testWidgets('it takes the place of the display on show and gives it back, windows stay', (
      tester,
    ) async {
      final (s, controls) = await _pumpMac(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-more-2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(controls.displayWindows, hasLength(1));
      expect(s.subscribedDisplayIds, [1, 2]);
      final asked = s.subscriptions.length;
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      // In the place of display 1, which the tab showed; the window is left alone.
      expect(s.subscribedDisplayIds, [matched, 2]);
      expect(s.subscriptions, hasLength(asked));
      await _toggleOff(tester, s);
      // What it was before comes back, with the window's display.
      expect(SessionDisplayViews.of(s)!.windowDisplays, {2});
      expect(s.subscribedDisplayIds, [1, 2]);
    });

    testWidgets('on its end the tab goes back to the display it was on', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _openDisplayMenu(tester);
      await tester.tap(item(2));
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [2]);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      expect(s.subscribedDisplayIds, [matched]);
      await _toggleOff(tester, s);
      expect(s.matchWindowState.enabled, isFalse);
      expect(s.subscribedDisplayIds, [2]);
      expect(s.activeDisplayId, 2);
      // The rows are what they were.
      expect(find.byKey(ValueKey('display-item-$matched')), findsNothing);
      expect(_enabled(tester, item(1)), isTrue);
    });

    testWidgets('the other side ending it gives the picture back too', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      s.simulateMatchWindowEnd();
      await _settle(tester);
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1]);
      expect(s.activeDisplayId, 1);
    });

    testWidgets('adding a virtual display does not change what is shown', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
      await tester.pumpAndSettle();
      expect(s.currentDisplays.any((d) => d.kind == RemoteDisplayKind.remoteVirtual), isTrue);
      expect(s.subscribedDisplayIds, [matched]);
      expect(controls.displayWindows, isEmpty);
      expect(SessionMatchWindow.of(s)!.following, isTrue);
      expect(s.resized, isEmpty);
    });

    testWidgets('where the host cannot send several displays, only the screen of the match shows', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(
        tester,
        session: _MacSession(
          options: const MockOptions.test(remoteVirtualDisplays: true, multiDisplay: false),
        ),
      );
      await _toggle(tester);
      final matched = s.matchWindowState.display!.id;
      expect(_enabled(tester, item(1)), isFalse);
      expect(_enabled(tester, item(2)), isFalse);
      expect(_enabled(tester, item(matched)), isTrue);
      expect(find.byKey(const ValueKey('display-menu-tiled')), findsNothing);
      expect(
        find.byTooltip(
          "The other computer's app is out of date: to show another display, "
          'turn off “Match window size” first',
        ),
        findsNWidgets(2),
      );
      await tester.tap(item(2), warnIfMissed: false);
      await _settle(tester);
      expect(s.subscribedDisplayIds, [matched]);
    });

    group('where the host\'s app cannot show several displays during a match', () {
      // It sends several displays at once as a rule; only the match is different.
      const oldHost = MockOptions.test(remoteVirtualDisplays: true, matchWindowMultiDisplay: false);
      const reason =
          "The other computer's app is out of date: to show another display, "
          'turn off “Match window size” first';
      final windowItem = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey &&
            (widget.key! as ValueKey).value.toString().startsWith('display-open-window-'),
      );

      testWidgets('is told apart from a host that has no several displays at all', (
        tester,
      ) async {
        final (s, _) = await _pumpMac(tester, session: _MacSession(options: oldHost));
        expect(s.supportsMultipleDisplays, isTrue);
        expect(s.matchWindowState.multiDisplay, isFalse);
        await _openDisplayMenu(tester);
        // Before the match everything is usable.
        for (final key in ['display-item-1', 'display-item-2', 'display-menu-tiled']) {
          expect(_enabled(tester, find.byKey(ValueKey(key))), isTrue, reason: key);
        }
        expect(find.byTooltip(reason), findsNothing);
      });

      testWidgets('the other displays and the tiled view wait, and the tooltip says why', (
        tester,
      ) async {
        final (s, _) = await _pumpMac(tester, session: _MacSession(options: oldHost));
        await _toggle(tester);
        final matched = s.matchWindowState.display!.id;
        expect(_enabled(tester, item(1)), isFalse);
        expect(_enabled(tester, item(2)), isFalse);
        expect(_enabled(tester, item(matched)), isTrue);
        // The tiled entry is there, greyed, rather than gone.
        expect(find.byKey(const ValueKey('display-menu-tiled')), findsOneWidget);
        expect(_enabled(tester, find.byKey(const ValueKey('display-menu-tiled'))), isFalse);
        expect(find.byTooltip(reason), findsNWidgets(3));
        await tester.tap(item(2), warnIfMissed: false);
        await tester.tap(find.byKey(const ValueKey('display-menu-tiled')), warnIfMissed: false);
        await _settle(tester);
        expect(s.subscribedDisplayIds, [matched]);
        expect(SessionDisplayViews.of(s)!.tiled, isFalse);
      });

      testWidgets('opening a display in a window or tab waits too', (tester) async {
        final (s, controls) = await _pumpMac(tester, session: _MacSession(options: oldHost));
        await _toggle(tester);
        final matched = s.matchWindowState.display!.id;
        await tester.tap(find.byKey(ValueKey('display-more-$matched')));
        await tester.pumpAndSettle();
        final tabItem = find.byKey(ValueKey('display-open-tab-$matched'));
        for (final action in [windowItem, tabItem]) {
          expect(action, findsOneWidget);
          expect(tester.widget<PopupMenuItem<Object?>>(action).enabled, isFalse);
          expect(find.descendant(of: action, matching: find.byTooltip(reason)), findsOneWidget);
          await tester.tap(action, warnIfMissed: false);
        }
        await tester.pumpAndSettle();
        expect(controls.displayWindows, isEmpty);
        expect(controls.displayTabs, isEmpty);
        expect(SessionDisplayViews.of(s)!.windowDisplays, isEmpty);
      });

      testWidgets('what was tiled comes back when the match is over', (tester) async {
        final (s, _) = await _pumpMac(tester, session: _MacSession(options: oldHost));
        final views = SessionDisplayViews.of(s)!;
        await views.setTiled(true);
        await tester.pump();
        expect(views.tiled, isTrue);
        await _toggle(tester);
        // The host shows nothing else: the tab is not left tiled, and follows the screen.
        expect(views.tiled, isFalse);
        expect(SessionMatchWindow.of(s)!.following, isTrue);
        expect(s.resized, isEmpty);
        await _toggleOff(tester, s);
        expect(views.tiled, isTrue);
        expect(_enabled(tester, find.byKey(const ValueKey('display-menu-tiled'))), isTrue);
        expect(find.byTooltip(reason), findsNothing);
      });

      testWidgets('after the switch is off all of it is as it was', (tester) async {
        final (s, _) = await _pumpMac(tester, session: _MacSession(options: oldHost));
        await _toggle(tester);
        await _toggleOff(tester, s);
        for (final key in ['display-item-1', 'display-item-2', 'display-menu-tiled']) {
          expect(_enabled(tester, find.byKey(ValueKey(key))), isTrue, reason: key);
        }
        await tester.tap(item(2));
        await tester.pumpAndSettle();
        expect(s.activeDisplayId, 2);
      });

      testWidgets('says the same in Chinese', (tester) async {
        await _pumpMac(
          tester,
          session: _MacSession(options: oldHost),
          brightness: Brightness.dark,
          locale: const Locale('zh'),
        );
        await _toggle(tester);
        expect(find.byTooltip('对方的应用版本较旧：要显示其他显示器，请先关闭「画面匹配窗口」'), findsNWidgets(3));
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('after the switch is off all of it is as it was', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _toggleOff(tester, s);
      for (final key in [
        'display-item-1',
        'display-item-2',
        'display-menu-tiled',
        'display-add-virtual',
      ]) {
        expect(_enabled(tester, find.byKey(ValueKey(key))), isTrue, reason: key);
      }
      await tester.tap(find.byKey(const ValueKey('display-item-2')));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
    });

    testWidgets('says why it waits, in Chinese and dark', (tester) async {
      final (s, _) = await _pumpMac(
        tester,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await _toggle(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await _openDisplayMenu(tester);
      expect(_subtitle(tester), '平铺时已暂停跟随（1000×600）');
      await _closeMenu(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-menu-tiled')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-item-2')));
      await tester.pumpAndSettle();
      await _openDisplayMenu(tester);
      expect(_subtitle(tester), '显示其他显示器时已暂停跟随（1000×600）');
      expect(s.resized, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('what was chosen for the device', () {
    testWidgets('is remembered when the switch and the HiDPI option are used', (tester) async {
      final memory = MatchWindowMemory.instance = MatchWindowMemory();
      final (_, _) = await _pumpMac(tester);
      expect(memory.of('office-mac'), isNull);
      await _toggle(tester);
      expect(memory.of('office-mac'), const MatchWindowChoice(on: true));
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi-off')));
      await tester.pumpAndSettle();
      expect(
        memory.of('office-mac'),
        const MatchWindowChoice(on: true, hiDpi: MatchHiDpi.off),
      );
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      expect(
        memory.of('office-mac'),
        const MatchWindowChoice(hiDpi: MatchHiDpi.off),
      );
    });

    testWidgets('turns it on by itself the next time, once it can be', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true, hiDpi: MatchHiDpi.on)},
      );
      final (s, _) = await _pumpMac(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
      expect((s.started.single.width, s.started.single.height), (1000, 600));
      // The choice of HiDPI is the one that was made.
      expect(s.started.single.hiDpi, isTrue);
      expect(s.matchWindowState.enabled, isTrue);
    });

    testWidgets('waits while the other computer cannot, and starts when it can', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _MacSession()..simulatePermissions({SessionPermission.view});
      await _pumpMac(tester, session: s);
      await tester.pump(const Duration(seconds: 1));
      expect(s.started, isEmpty);
      s.simulatePermissions({SessionPermission.view, SessionPermission.input});
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
    });

    testWidgets('does not start for a device that did not choose it', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'another-mac': const MatchWindowChoice(on: true)},
      );
      final (s, _) = await _pumpMac(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(s.started, isEmpty);
    });
  });

  group('when it does not work', () {
    testWidgets('says why, without a dialog, and the normal picture stays', (tester) async {
      final s = _MacSession(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowFailureCode: 'virtual_display_creation_failed',
        ),
      );
      final active = s.activeDisplayId;
      await _pumpMac(tester, session: s);
      await _toggle(tester);
      expect(
        find.text(
          'Window matching did not start: the other computer could not create the screen; '
          'try again in a moment. Showing the normal picture.',
        ),
        findsOneWidget,
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(s.matchWindowState.enabled, isFalse);
      expect(s.activeDisplayId, active);
      // The switch is off again, and tries once more when it is pressed.
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(s.started, hasLength(1));
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      expect(s.started, hasLength(2));
    });

    testWidgets('a failure on its own start does not repeat', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _MacSession(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowFailureCode: 'virtual_display_host_limit',
        ),
      );
      await _pumpMac(tester, session: s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
      expect(find.textContaining('the other computer has reached its limit'), findsOneWidget);
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(seconds: 2));
      expect(s.started, hasLength(1));
    });

    testWidgets('reads in Chinese', (tester) async {
      final s = _MacSession(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowFailureCode: 'virtual_display_move_failed',
        ),
      );
      await _pumpMac(tester, session: s, locale: const Locale('zh'));
      await _toggle(tester);
      expect(
        find.text('画面匹配窗口没能开启：对方电脑没能移动窗口。已显示普通画面。'),
        findsOneWidget,
      );
    });

    testWidgets('the other side ending it is told once, and it does not come back by itself', (
      tester,
    ) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final (s, _) = await _pumpMac(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.matchWindowState.enabled, isTrue);
      s.simulateMatchWindowEnd();
      await _settle(tester);
      expect(
        find.text(
          'The other computer ended window matching. Showing the normal picture; you can turn it '
          'on again from the display menu.',
        ),
        findsOneWidget,
      );
      // Long enough to read three parts of a sentence, then it goes by itself.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 4));
      expect(find.byType(SnackBar), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      await _window(tester, size: const Size(900, 600));
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(SnackBar), findsNothing);
      expect(s.started, hasLength(1));
      expect(s.resized, isEmpty);
    });

    testWidgets('an ending with a reason says the reason', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      s.simulateMatchWindowEnd(failureCode: 'virtual_display_accessibility_denied');
      await _settle(tester);
      expect(
        find.text(
          'Window matching ended: the other computer has not given the app Accessibility '
          'permission, so it cannot move windows; allow it in System Settings there. '
          'Showing the normal picture.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the end of the session is not told as the other side ending it', (tester) async {
      final (s, _) = await _pumpMac(tester);
      await _toggle(tester);
      await _closeMenu(tester);
      await s.close();
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Window matching'), findsNothing);
    });
  });
}
