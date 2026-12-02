import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart' show SystemMouseCursor, SystemMouseCursors;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

import '_harness.dart';

/// Installs a settings controller holding [settings], as the app does at start-up.
Future<SettingsController> useSettings(AppSettings settings) async {
  final client = MockKubeDeskClient(options: MockOptions.test(initialSettings: settings));
  KubeDeskClient.instance = client;
  await client.start(dataDir: 'test');
  final controller = SettingsController(client);
  SettingsController.instance = controller;
  await controller.load();
  return controller;
}

Future<TestGesture> _mouse(WidgetTester tester, Offset at, {int buttons = kPrimaryButton}) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
  await g.addPointer(location: at);
  addTearDown(g.removePointer);
  return g;
}

SystemMouseCursor? _cursorOf() =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;

Future<ui.Image> _shape(WidgetTester tester) async =>
    (await tester.runAsync(() => createTestImage(width: 12, height: 20)))!;

/// Lets a closing menu finish. The session page never goes idle (its toolbar
/// and badges animate), so `pumpAndSettle` would wait forever.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openMenu(WidgetTester tester, IconData icon) async {
  await tester.tap(find.byIcon(icon));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Finder _entry(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byType(MenuItemButton),
);

bool _checked(WidgetTester tester, String label) => find
    .descendant(of: _entry(label), matching: find.byIcon(Icons.check_rounded))
    .evaluate()
    .isNotEmpty;

void main() {
  // 1000x600 window, fit mode: the picture is 1000 x 562.5 at y = 18.75.
  const centre = Offset(500, 300);

  group('a new session starts from the display preferences', () {
    for (final (setting, mode) in [
      (DisplayScale.fit, VideoScaleMode.fit),
      (DisplayScale.original, VideoScaleMode.original),
      (DisplayScale.stretch, VideoScaleMode.stretch),
    ]) {
      testWidgets('default scale ${setting.name}', (tester) async {
        await useSettings(AppSettings(defaultScale: setting));
        final s = FakeRemoteSession();
        expect(SessionViewState.of(s).scaleMode, mode);
      });
    }

    testWidgets('without saved settings the defaults apply', (tester) async {
      final s = FakeRemoteSession();
      final view = SessionViewState.of(s);
      expect(view.showRemoteCursor, isTrue);
      expect(view.swapMouseButtons, isFalse);
    });

    testWidgets('cursor and button choices are copied', (tester) async {
      await useSettings(const AppSettings(showRemoteCursor: false, swapMouseButtons: true));
      final view = SessionViewState.of(FakeRemoteSession());
      expect(view.showRemoteCursor, isFalse);
      expect(view.swapMouseButtons, isTrue);
    });
  });

  group('swapped mouse buttons', () {
    Future<void> click(WidgetTester tester, TestGesture g) async {
      await g.down(centre);
      await g.up();
      await tester.pump();
    }

    testWidgets('a session of a swapping setup sends the other button', (tester) async {
      await useSettings(const AppSettings(swapMouseButtons: true));
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final g = await _mouse(tester, centre);
      await click(tester, g);
      expect(s.log, containsAllInOrder(['button right down', 'button right up']));
      expect(s.log, isNot(contains('button left down')));
      s.log.clear();
      await g.removePointer();
      final secondary = await _mouse(tester, centre, buttons: kSecondaryButton);
      await click(tester, secondary);
      expect(s.log, containsAllInOrder(['button left down', 'button left up']));
    });

    testWidgets('without swapping the buttons are sent as pressed', (tester) async {
      await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final g = await _mouse(tester, centre);
      await click(tester, g);
      expect(s.log, containsAllInOrder(['button left down', 'button left up']));
    });

    testWidgets('a button pressed before the switch is released as the one that went down', (
      tester,
    ) async {
      await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final view = SessionViewState.of(s);
      final g = await _mouse(tester, centre);
      await g.down(centre);
      await tester.pump();
      view.swapMouseButtons = true;
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(s.log, containsAllInOrder(['button left down', 'button left up']));
      expect(s.log, isNot(contains('button right up')));
    });
  });

  group('the remote cursor', () {
    testWidgets('is drawn and replaces the local pointer by default', (tester) async {
      await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      s.emitCursor(RemoteCursor(shape: await _shape(tester), position: const Offset(100, 100)));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(_cursorOf(), SystemMouseCursors.none);
    });

    testWidgets('switched off, the local pointer stays visible and input keeps working', (
      tester,
    ) async {
      await useSettings(const AppSettings(showRemoteCursor: false));
      final s = FakeRemoteSession();
      s.emitCursor(RemoteCursor(shape: await _shape(tester), position: const Offset(100, 100)));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(_cursorOf(), SystemMouseCursors.basic);
      await g.down(centre);
      await g.up();
      await tester.pump();
      expect(s.log, contains('button left down'));
    });
  });

  group('the toolbar changes only this session', () {
    testWidgets('showing the remote cursor is a checked entry of the display menu', (tester) async {
      final settings = await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final view = SessionViewState.of(s);
      await _openMenu(tester, Icons.fit_screen_outlined);
      expect(_checked(tester, 'Show remote cursor'), isTrue);
      await tester.tap(find.text('Show remote cursor'));
      await _settle(tester);
      expect(view.showRemoteCursor, isFalse);
      expect(settings.value.showRemoteCursor, isTrue);
      await _openMenu(tester, Icons.fit_screen_outlined);
      expect(_checked(tester, 'Show remote cursor'), isFalse);
    });

    testWidgets('swapping the buttons is a checked entry of the more menu', (tester) async {
      final settings = await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final view = SessionViewState.of(s);
      await openToolbarMore(tester);
      expect(_checked(tester, 'Swap mouse buttons'), isFalse);
      await tester.tap(find.text('Swap mouse buttons'));
      await _settle(tester);
      expect(view.swapMouseButtons, isTrue);
      expect(settings.value.swapMouseButtons, isFalse);
      await openToolbarMore(tester);
      expect(_checked(tester, 'Swap mouse buttons'), isTrue);
    });

    testWidgets('the display mode picked in the toolbar does not touch the default', (
      tester,
    ) async {
      final settings = await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await _openMenu(tester, Icons.fit_screen_outlined);
      await tester.tap(find.text('Stretch to window'));
      await _settle(tester);
      expect(SessionViewState.of(s).scaleMode, VideoScaleMode.stretch);
      expect(settings.value.defaultScale, DisplayScale.fit);
    });

    testWidgets('changing the settings later leaves a running session alone', (tester) async {
      final settings = await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final view = SessionViewState.of(s);
      await settings.update(
        (v) => v.copyWith(
          defaultScale: DisplayScale.original,
          showRemoteCursor: false,
          swapMouseButtons: true,
        ),
      );
      await tester.pump();
      expect(view.scaleMode, VideoScaleMode.fit);
      expect(view.showRemoteCursor, isTrue);
      expect(view.swapMouseButtons, isFalse);
      // A session that opens afterwards takes the new values.
      final next = SessionViewState.of(FakeRemoteSession());
      expect(next.scaleMode, VideoScaleMode.original);
      expect(next.showRemoteCursor, isFalse);
      expect(next.swapMouseButtons, isTrue);
    });

    testWidgets('the choices survive a rebuilt page, as when the tab moves to another window', (
      tester,
    ) async {
      await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      final controls = FakeWindowControls();
      await pumpSession(tester, SessionPage(session: s), controls: controls);
      SessionViewState.of(s)
        ..showRemoteCursor = false
        ..swapMouseButtons = true;
      await tester.pump();
      await pumpSession(
        tester,
        SessionPage(key: UniqueKey(), session: s),
        controls: controls,
      );
      final view = SessionViewState.of(s);
      expect(view.showRemoteCursor, isFalse);
      expect(view.swapMouseButtons, isTrue);
      final g = await _mouse(tester, centre);
      await g.down(centre);
      await g.up();
      await tester.pump();
      expect(s.log, contains('button right down'));
    });

    testWidgets('the swap entry is off, with the reason, while the other side grants no input', (
      tester,
    ) async {
      await useSettings(const AppSettings());
      final s = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'prefs-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.input),
      );
      await _settle(tester);
      await openToolbarMore(tester);
      expect(tester.widget<MenuItemButton>(_entry('Swap mouse buttons')).onPressed, isNull);
      expect(find.byTooltip('Not allowed by the other side'), findsWidgets);
    });
  });

  for (final (name, brightness, locale, show, swap) in [
    ('dark, zh', Brightness.dark, const Locale('zh'), '显示远端光标', '交换鼠标左右键'),
    ('light, en', Brightness.light, const Locale('en'), 'Show remote cursor', 'Swap mouse buttons'),
  ]) {
    testWidgets('the menus fit a narrow window ($name)', (tester) async {
      await useSettings(const AppSettings());
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(480, 360),
        brightness: brightness,
        locale: locale,
      );
      await _openMenu(tester, Icons.fit_screen_outlined);
      expect(find.text(show), findsOneWidget);
      await tester.tapAt(const Offset(5, 340));
      await _settle(tester);
      await openToolbarMore(tester);
      expect(find.text(swap), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
