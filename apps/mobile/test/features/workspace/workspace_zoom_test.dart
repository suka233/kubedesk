import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_zoom.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';
import '../../support/workspace_fakes.dart';
import '../../support/workspace_page.dart';

const _terminal = 12;
const _notes = 10;
const _terminalApp = 'com.apple.Terminal';

String? levelText(WidgetTester tester) => tester.widget<Text>(key('ws-zoom-label')).data;

bool buttonEnabled(WidgetTester tester, String k) =>
    tester
        .widget<InkResponse>(find.descendant(of: key(k), matching: find.byType(InkResponse)))
        .onTap !=
    null;

/// Enters the workspace and chooses [window].
Future<Setup> inside(
  WidgetTester tester, {
  int window = _terminal,
  SpySession? session,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) async {
  final s = await pumpPage(
    tester,
    session: session,
    size: size,
    textScale: textScale,
    settings: settings,
  );
  await enterWorkspace(tester);
  await chooseWindow(tester, window);
  return s;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSessionCoach();
  });

  test('the level reads as +2, −3 or 0', () {
    expect(zoomLevelLabel(2), '+2');
    expect(zoomLevelLabel(8), '+8');
    expect(zoomLevelLabel(0), '0');
    expect(zoomLevelLabel(-3), '−3');
  });

  group('showing and hiding', () {
    testWidgets('an app with zoom shortcuts has the control, at level 0', (tester) async {
      await inside(tester);
      expect(key('ws-zoom'), findsOneWidget);
      expect(key('ws-zoom-in'), findsOneWidget);
      expect(key('ws-zoom-out'), findsOneWidget);
      expect(levelText(tester), '0');
      expect(find.byTooltip('Bigger text'), findsOneWidget);
      expect(find.byTooltip('Smaller text'), findsOneWidget);
    });

    testWidgets('an app without them has none', (tester) async {
      await inside(tester, window: _notes);
      expect(key('ws-zoom'), findsNothing);
      expect(key('ws-bar-switch'), findsOneWidget, reason: 'the workspace itself is there');
    });

    testWidgets('it follows the window: gone for Notes, back for Terminal', (tester) async {
      await inside(tester);
      expect(key('ws-zoom'), findsOneWidget);
      await tester.tap(key('ws-bar-switch'));
      await settle(tester);
      await chooseWindow(tester, _notes);
      expect(key('ws-zoom'), findsNothing);
      await tester.tap(key('ws-bar-switch'));
      await settle(tester);
      await chooseWindow(tester, _terminal);
      expect(key('ws-zoom'), findsOneWidget);
    });

    testWidgets('a computer that does not offer zoom has none, even for Terminal', (tester) async {
      await inside(
        tester,
        session: SpySession(
          capabilities: WorkspaceCapability.values.toSet()..remove(WorkspaceCapability.zoom),
        ),
      );
      expect(key('ws-zoom'), findsNothing);
    });

    testWidgets('nothing before a window is chosen, and nothing outside the workspace', (
      tester,
    ) async {
      await pumpPage(tester);
      expect(key('ws-zoom'), findsNothing);
      await enterWorkspace(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(key('ws-zoom'), findsNothing);
    });

    testWidgets('leaving the workspace takes it away', (tester) async {
      await inside(tester);
      await tester.tap(key('ws-bar-leave'));
      await settle(tester);
      expect(key('ws-zoom'), findsNothing);
    });
  });

  group('the level', () {
    testWidgets('the level the other computer remembers is there at once, without a word', (
      tester,
    ) async {
      final s = await inside(
        tester,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: 3}),
      );
      expect(levelText(tester), '+3');
      // Applied when the window was chosen; the phone only shows it.
      expect(s.spy.calls.where((c) => c.startsWith('zoom')), isEmpty);
      expect(find.textContaining('zoom'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('bigger and smaller move it one step each and show the new level', (
      tester,
    ) async {
      final s = await inside(tester);
      await tester.tap(key('ws-zoom-in'));
      await settle(tester);
      await tester.tap(key('ws-zoom-in'));
      await settle(tester);
      expect(levelText(tester), '+2');
      expect(s.spy.calls.where((c) => c.startsWith('zoom')), ['zoom in', 'zoom in']);

      await tester.tap(key('ws-zoom-out'));
      await settle(tester);
      await tester.tap(key('ws-zoom-out'));
      await settle(tester);
      await tester.tap(key('ws-zoom-out'));
      await settle(tester);
      expect(levelText(tester), '−1');
      expect(s.spy.calls.where((c) => c.startsWith('zoom')).length, 5);
      expect(s.spy.calls.last, 'zoom out');
    });

    testWidgets('a level that the other side changes shows up too', (tester) async {
      final s = await inside(tester);
      await s.spy.zoom.zoomIn();
      await settle(tester);
      expect(levelText(tester), '+1');
    });

    testWidgets('the ends are the ends: no more steps at +8 or −8', (tester) async {
      await inside(tester, session: SpySession(workspaceZoomPreferences: {_terminalApp: 8}));
      expect(levelText(tester), '+8');
      expect(buttonEnabled(tester, 'ws-zoom-in'), isFalse);
      expect(buttonEnabled(tester, 'ws-zoom-out'), isTrue);
    });

    testWidgets('and at the other end', (tester) async {
      await inside(tester, session: SpySession(workspaceZoomPreferences: {_terminalApp: -8}));
      expect(levelText(tester), '−8');
      expect(buttonEnabled(tester, 'ws-zoom-in'), isTrue);
      expect(buttonEnabled(tester, 'ws-zoom-out'), isFalse);
    });
  });

  group('back to the original size', () {
    testWidgets('is in the menu of the level, which only opens once there is something to undo', (
      tester,
    ) async {
      final s = await inside(tester);
      expect(key('ws-zoom-level'), findsNothing, reason: 'level 0: just the number');
      await tester.tap(key('ws-zoom-in'));
      await settle(tester);
      await tester.tap(key('ws-zoom-in'));
      await settle(tester);
      expect(key('ws-zoom-level'), findsOneWidget);
      expect(find.text('Restore original size'), findsNothing);

      await tester.tap(key('ws-zoom-level'));
      await settle(tester);
      expect(find.text('Restore original size'), findsOneWidget);
      await tester.tap(key('ws-zoom-restore'));
      await settle(tester);
      expect(s.spy.calls.last, 'zoom restore');
      expect(levelText(tester), '0');
      expect(key('ws-zoom-level'), findsNothing);
      expect(find.text('Restore original size'), findsNothing);
    });

    testWidgets('works from a negative level and from a remembered one', (tester) async {
      final s = await inside(
        tester,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: -2}),
      );
      expect(levelText(tester), '−2');
      await tester.tap(key('ws-zoom-level'));
      await settle(tester);
      await tester.tap(key('ws-zoom-restore'));
      await settle(tester);
      expect(s.spy.calls.last, 'zoom restore');
      expect(levelText(tester), '0');
    });

    testWidgets('dismissing the menu changes nothing', (tester) async {
      final s = await inside(
        tester,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: 1}),
      );
      await tester.tap(key('ws-zoom-level'));
      await settle(tester);
      await tester.tapAt(const Offset(20, 300));
      await settle(tester);
      expect(find.text('Restore original size'), findsNothing);
      expect(levelText(tester), '+1');
      expect(s.spy.calls.where((c) => c.startsWith('zoom')), isEmpty);
    });
  });

  group('when it is refused', () {
    testWidgets('without keyboard and mouse the level shows and the buttons do not answer', (
      tester,
    ) async {
      final s = await pumpPage(
        tester,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: 2}),
      );
      await enterWorkspace(tester);
      await chooseWindow(tester, _terminal);
      // Mock: nothing is applied without the input grant, so it shows 0.
      await s.session.setViewOnly(true);
      await settle(tester);
      expect(key('ws-zoom'), findsOneWidget);
      expect(buttonEnabled(tester, 'ws-zoom-in'), isFalse);
      expect(buttonEnabled(tester, 'ws-zoom-out'), isFalse);
      await tester.tap(key('ws-zoom-in'), warnIfMissed: false);
      await settle(tester);
      expect(s.spy.calls.where((c) => c.startsWith('zoom')), isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the buttons come back with the permission', (tester) async {
      final s = await pumpPage(tester);
      await s.session.setViewOnly(true);
      await enterWorkspace(tester);
      await chooseWindow(tester, _terminal);
      expect(buttonEnabled(tester, 'ws-zoom-in'), isFalse);
      await s.session.setViewOnly(false);
      await settle(tester);
      expect(buttonEnabled(tester, 'ws-zoom-in'), isTrue);
      await tester.pump(const Duration(seconds: 6));
    });

    for (final (status, text) in [
      (WorkspaceStatus.unsupported, 'This app can’t be zoomed from here.'),
      (
        WorkspaceStatus.permissionDenied,
        'Not allowed: the computer hasn’t granted keyboard and mouse.',
      ),
      (WorkspaceStatus.busy, 'The computer is busy. Try again in a moment.'),
      (
        WorkspaceStatus.unavailable,
        'The workspace isn’t available right now. Check the connection.',
      ),
    ]) {
      testWidgets('a step that comes back ${status.name} is said', (tester) async {
        final s = await inside(tester);
        s.spy.scripted['zoomIn'] = WorkspaceResult(status);
        await tester.tap(key('ws-zoom-in'));
        await settle(tester);
        expect(find.text(text), findsOneWidget);
        expect(levelText(tester), '0');
        await tester.pump(const Duration(seconds: 4));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text(text), findsNothing);
      });
    }

    testWidgets('a refused restore is said too', (tester) async {
      final s = await inside(
        tester,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: 2}),
      );
      s.spy.scripted['zoomRestore'] = const WorkspaceResult(WorkspaceStatus.systemDenied);
      await tester.tap(key('ws-zoom-level'));
      await settle(tester);
      await tester.tap(key('ws-zoom-restore'));
      await settle(tester);
      expect(
        find.text(
          'The computer’s system refused this. You may need to allow it on the computer first.',
        ),
        findsOneWidget,
      );
      expect(levelText(tester), '+2');
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('in Chinese', () {
    const zh = AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh);

    testWidgets('the words', (tester) async {
      await inside(
        tester,
        settings: zh,
        session: SpySession(workspaceZoomPreferences: {_terminalApp: 2}),
      );
      expect(find.byTooltip('放大'), findsOneWidget);
      expect(find.byTooltip('缩小'), findsOneWidget);
      expect(find.byTooltip('放大级数 +2'), findsOneWidget);
      await tester.tap(key('ws-zoom-level'));
      await settle(tester);
      expect(find.text('恢复原大小'), findsOneWidget);
    });

    testWidgets('a refusal', (tester) async {
      final s = await inside(tester, settings: zh);
      s.spy.scripted['zoomOut'] = const WorkspaceResult(WorkspaceStatus.unsupported);
      await tester.tap(key('ws-zoom-out'));
      await settle(tester);
      expect(find.text('这个 App 不支持从这里放大缩小'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('the place it takes', () {
    for (final (name, size, scale, settings) in [
      ('320x568', const Size(320, 568), 1.0, const AppSettings(serverAddress: kTestServer)),
      (
        '320x568, large text, Chinese, dark',
        const Size(320, 568),
        1.5,
        const AppSettings(
          serverAddress: kTestServer,
          theme: ThemeSetting.dark,
          language: LanguageSetting.zh,
        ),
      ),
      ('landscape', kPhoneLandscape, 1.0, const AppSettings(serverAddress: kTestServer)),
      (
        'landscape, 360 high',
        const Size(640, 360),
        1.0,
        const AppSettings(serverAddress: kTestServer),
      ),
    ]) {
      testWidgets('is small and out of the way: $name', (tester) async {
        await inside(
          tester,
          size: size,
          textScale: scale,
          settings: settings,
          session: SpySession(workspaceZoomPreferences: {_terminalApp: 2}),
        );
        expect(tester.takeException(), isNull);
        final box = tester.getRect(key('ws-zoom'));
        // At the right edge, between the bar and the toolbar, left of the scroll bar; not
        // wider than a button.
        expect(box.right, size.width - 8 - kScrollBarWidth);
        expect(box.width, lessThanOrEqualTo(44));
        expect(box.top, greaterThanOrEqualTo(52));
        expect(box.bottom, lessThanOrEqualTo(size.height - 64));
        expect(box.height, lessThan(130));
        // Not over the buttons of the bar.
        expect(box.top, greaterThan(tester.getRect(key('ws-bar-leave')).bottom - 1));

        // It works where it is.
        await tester.tap(key('ws-zoom-in'));
        await settle(tester);
        expect(levelText(tester), '+3');
        await tester.tap(key('ws-zoom-level'));
        await settle(tester);
        expect(find.byKey(const ValueKey('ws-zoom-restore')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(4, 4));
        await settle(tester);
      });
    }

    testWidgets('folding the toolbar gives it the room under it, and it stays reachable', (
      tester,
    ) async {
      final s = await inside(tester, size: const Size(640, 360));
      await tester.tap(find.byTooltip('Hide toolbar'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      final box = tester.getRect(key('ws-zoom'));
      final fold = tester.getRect(find.byTooltip('Show toolbar'));
      expect(box.bottom, lessThanOrEqualTo(fold.top));
      await tester.tap(key('ws-zoom-in'));
      await settle(tester);
      expect(s.spy.calls, contains('zoom in'));
    });

    testWidgets('a keyboard that takes most of the screen shrinks it instead of overflowing', (
      tester,
    ) async {
      await inside(tester, size: const Size(640, 360));
      tester.view.viewInsets = const FakeViewPadding(bottom: 170 * 3);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      final box = tester.getRect(key('ws-zoom'));
      expect(box.top, greaterThanOrEqualTo(52 - 0.5));
      expect(box.bottom, lessThanOrEqualTo(360 - 170 - 64 + 0.5));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the touches on the window next to it still reach the window', (tester) async {
      final s = await inside(tester);
      final before = inputs(s.session).length;
      final tap = await tester.startGesture(const Offset(100, 52 + 364));
      await tester.pump(const Duration(milliseconds: 50));
      await tap.up();
      await tester.pump(const Duration(milliseconds: 500));
      final log = inputs(s.session).skip(before);
      expect(log, contains('button left down'));
    });
  });
}
