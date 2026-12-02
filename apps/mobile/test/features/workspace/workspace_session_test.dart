import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_screenshot.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';
import '../../support/workspace_fakes.dart';
import '../../support/workspace_page.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSessionCoach();
  });

  group('the entry', () {
    testWidgets('is offered in the options and in the touch mode picker', (tester) async {
      await pumpPage(tester);
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsOneWidget);
      expect(find.text('Window workspace'), findsOneWidget);
      expect(key('session-workspace-exit'), findsNothing);
      await tester.tapAt(const Offset(195, 60));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.touch_app_outlined));
      await settle(tester);
      expect(key('picker-workspace-entry'), findsOneWidget);
    });

    testWidgets('is absent when the other computer offers no workspace', (tester) async {
      await pumpPage(tester, session: SpySession(workspace: false));
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsNothing);
      expect(find.text('Window workspace'), findsNothing);
      await tester.tapAt(const Offset(195, 60));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.touch_app_outlined));
      await settle(tester);
      expect(key('picker-workspace-entry'), findsNothing);
      expect(find.text('Touch mode'), findsWidgets, reason: 'the picker itself is there');
    });

    testWidgets('is absent for a mock that says it has no workspace at all', (tester) async {
      await pumpPage(
        tester,
        session: SpySession(options: const MockOptions.test(workspaceSupported: false)),
      );
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsNothing);
    });

    for (final missing in [WorkspaceCapability.list, WorkspaceCapability.select]) {
      testWidgets('is absent when the computer cannot ${missing.name}', (tester) async {
        await pumpPage(
          tester,
          session: SpySession(capabilities: WorkspaceCapability.values.toSet()..remove(missing)),
        );
        await openOptions(tester);
        expect(key('session-workspace-entry'), findsNothing);
      });
    }

    testWidgets('stays when only the operations on apps are missing', (tester) async {
      await pumpPage(
        tester,
        session: SpySession(
          capabilities: {WorkspaceCapability.list, WorkspaceCapability.select},
        ),
      );
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsOneWidget);
    });

    testWidgets('is there from the touch mode picker, too', (tester) async {
      final s = await pumpPage(tester);
      await tester.tap(find.byIcon(Icons.touch_app_outlined));
      await settle(tester);
      await tester.tap(key('picker-workspace-entry'));
      await settle(tester);
      expect(s.spy.screens, hasLength(1));
      expect(find.text('Apps and windows'), findsWidgets);
    });
  });

  group('starting', () {
    testWidgets('reports the area left under the bar and above the toolbar, in pixels', (
      tester,
    ) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      final screen = s.spy.screens.single;
      // 390 x 844 points at 3x; the bar takes 52 and the toolbar 64.
      expect(screen.width, 1170);
      expect(screen.height, (844 - 52 - 64) * 3);
      expect(screen.scale, 3);
      expect(screen.orientation, WorkspaceOrientation.portrait);
      expect(s.spy.calls.first, startsWith('screen '));
      // The list of apps and windows opens by itself.
      expect(find.text('Apps and windows'), findsWidgets);
      expect(find.text('Project notes'), findsOneWidget);
    });

    testWidgets('a refusal keeps the phone on the whole screen and says so', (tester) async {
      final s = await pumpPage(tester);
      s.spy.scripted['screen'] = const WorkspaceResult(WorkspaceStatus.invalidRequest);
      await enterWorkspace(tester);
      expect(find.text('Couldn’t start the window workspace. Try again.'), findsOneWidget);
      expect(key('ws-bar-switch'), findsNothing);
      expect(find.text('Apps and windows'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('leaves the saved touch mode alone and uses the touchpad gestures', (
      tester,
    ) async {
      final s = await pumpPage(tester, mode: TouchMode.direct);
      expect(find.byIcon(Icons.ads_click_rounded), findsOneWidget);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(s.prefs.touchMode, TouchMode.direct, reason: 'the saved choice is untouched');
      expect(find.byIcon(Icons.ads_click_rounded), findsNothing);
      expect(key('toolbar-windows'), findsOneWidget, reason: 'the mode button gives way');
      // The scroll bar lies along the right edge of the window's picture, between the bar
      // and the toolbar, and the zoom control gives way to it.
      final bar = tester.getRect(find.byType(RemoteScrollBar));
      expect(bar.right, 390);
      expect(bar.top, greaterThanOrEqualTo(52));
      expect(bar.bottom, lessThanOrEqualTo(844 - 64));
      expect(tester.getRect(key('ws-bar-leave')).bottom, lessThanOrEqualTo(bar.top));
      // The cursor of the window is the phone's own, and is drawn like on the display.
      expect(tester.widget<RemoteSurface>(find.byType(RemoteSurface)).showRemoteCursor, isTrue);
      // A tap clicks where the cursor is (the middle of the window to begin with), not
      // where the finger is.
      final tap = await tester.startGesture(const Offset(100, 200));
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump(ms(500));
      final log = inputs(s.session);
      expect(log, contains('button left down'));
      final move = log.firstWhere((l) => l.startsWith('move '));
      final at = move.substring(5).split(',').map(double.parse).toList();
      // The window is 386 pixels wide and 720 high in the picture area of 390 x 728 points.
      expect(at[0], closeTo(386 / 2, 6));
      expect(at[1], closeTo(720 / 2, 6));
    });

    testWidgets('the options show the way out and lock the touch mode', (tester) async {
      await pumpPage(tester, mode: TouchMode.touchpad);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsNothing);
      expect(key('session-workspace-exit'), findsOneWidget);
      expect(find.text('Leave window workspace'), findsOneWidget);
      expect(find.text('The window workspace always uses touchpad gestures'), findsOneWidget);
    });
  });

  group('the window picture', () {
    testWidgets('the bar names the window and the touches map onto it', (tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(find.text('Project notes'), findsOneWidget);
      expect(key('ws-bar-original'), findsNothing);
      expect(
        find.text('Can’t resize this window, so it’s shown at its original size.'),
        findsNothing,
      );
      final target = s.spy.currentTarget!;
      expect((target.width, target.height), (386, 720));
      // The centre of the picture area is the centre of the window.
      final before = inputs(s.session).length;
      final tap = await tester.startGesture(const Offset(195, 52 + 364));
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump(ms(500));
      final moves = inputs(s.session).skip(before).where((l) => l.startsWith('move')).toList();
      expect(moves.first, startsWith('move 193.'));
      expect(moves.first, contains(',360'));
    });

    testWidgets('a window that cannot be resized: said once, marked on the bar, still usable', (
      tester,
    ) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 12);
      expect(
        find.text('Can’t resize this window, so it’s shown at its original size.'),
        findsOneWidget,
      );
      expect(key('ws-bar-original'), findsOneWidget);
      expect(find.text('Shown at original size'), findsOneWidget);
      expect((s.spy.currentTarget!.width, s.spy.currentTarget!.height), (640, 480));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(ms(400));
      expect(
        find.text('Can’t resize this window, so it’s shown at its original size.'),
        findsNothing,
        reason: 'the note goes away; the bar keeps the mark',
      );
      expect(key('ws-bar-original'), findsOneWidget);
      // Touches still reach the window, in its own pixels (640 x 480).
      final before = inputs(s.session).length;
      final tap = await tester.startGesture(const Offset(195, 52 + 364));
      await tester.pump(ms(50));
      await tap.up();
      await tester.pump(ms(500));
      final moves = inputs(s.session).skip(before).where((l) => l.startsWith('move')).toList();
      expect(moves.first, startsWith('move 3'));
    });

    testWidgets('without keyboard and mouse permission the note says so', (tester) async {
      final s = await pumpPage(tester);
      await s.session.setViewOnly(true);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(
        find.text(
          'No keyboard and mouse permission, so the window can’t be resized and is shown at its original size.',
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a window that could not be brought to the front is still shown', (tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      s.spy.scripted['select'] = const WorkspaceResult(
        WorkspaceStatus.success,
        resizeStatus: WorkspaceStatus.success,
        focusStatus: WorkspaceStatus.systemDenied,
      );
      await chooseWindow(tester, 10);
      expect(
        find.text(
          'Couldn’t bring the window to the front on the computer, but you can still see it.',
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the window closing on the other computer is said, and the bar asks for one', (
      tester,
    ) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await s.spy.closeWindow(10);
      await settle(tester);
      expect(find.text('That window was closed. Choose another one.'), findsOneWidget);
      expect(find.text('Choose a window'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the bar opens the list again; so does the toolbar', (tester) async {
      await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await tester.tap(key('ws-bar-switch'));
      await settle(tester);
      expect(key('ws-current-10'), findsOneWidget);
      await chooseWindow(tester, 11);
      expect(find.text('Personal notes'), findsOneWidget);
      await tester.tap(key('toolbar-windows'));
      await settle(tester);
      expect(key('ws-current-11'), findsOneWidget);
    });
  });

  group('reporting the screen again', () {
    Future<Setup> inside(WidgetTester tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(s.spy.screens, hasLength(1));
      return s;
    }

    testWidgets('a turn of the phone', (tester) async {
      final s = await inside(tester);
      tester.view.physicalSize = const Size(844, 390) * 3;
      await tester.pump();
      await tester.pump(ms(50));
      expect(s.spy.screens, hasLength(1));
      await tester.pump(ms(200));
      expect(s.spy.screens, hasLength(2));
      final screen = s.spy.screens.last;
      expect(screen.orientation, WorkspaceOrientation.landscape);
      expect(screen.width, 844 * 3);
      expect(screen.height, (390 - 52 - 64) * 3);
      await tester.pump(const Duration(seconds: 1));
      expect(s.spy.screens, hasLength(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a keyboard: once, when it has settled', (tester) async {
      final s = await inside(tester);
      for (final h in [60.0, 140.0, 220.0, 300.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: h * 3);
        await tester.pump(ms(50));
      }
      await tester.pump(ms(300));
      expect(s.spy.screens, hasLength(1), reason: 'not settled for long enough yet');
      await tester.pump(ms(300));
      expect(s.spy.screens, hasLength(2));
      expect(s.spy.screens.last.height, (844 - 300 - 52 - 64) * 3);
      // Gone again: back to the first size.
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump(ms(100));
      expect(s.spy.screens, hasLength(2));
      await tester.pump(ms(600));
      expect(s.spy.screens, hasLength(3));
      expect(s.spy.screens.last.height, (844 - 52 - 64) * 3);
    });

    testWidgets('a keyboard that comes and goes at once sends nothing', (tester) async {
      final s = await inside(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 900);
      await tester.pump(ms(100));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump(ms(16));
      await tester.pump(const Duration(seconds: 2));
      expect(s.spy.screens, hasLength(1));
    });

    testWidgets('the keyboard of the search over the list sends nothing either', (tester) async {
      final s = await inside(tester);
      await tester.tap(key('ws-bar-switch'));
      await settle(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 900);
      await tester.pump(const Duration(seconds: 2));
      expect(s.spy.screens, hasLength(1));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump(ms(100));
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(s.spy.screens, hasLength(1), reason: 'the size is what it was');
    });

    testWidgets('folding the toolbar gives its room to the window', (tester) async {
      final s = await inside(tester);
      await tester.tap(find.byTooltip('Hide toolbar'));
      await tester.pump(ms(600));
      await tester.pump(ms(600));
      expect(s.spy.screens, hasLength(2));
      expect(s.spy.screens.last.height, (844 - 52) * 3);
    });
  });

  group('leaving', () {
    testWidgets('the bar closes the workspace, and the whole screen comes back', (tester) async {
      final s = await pumpPage(tester, mode: TouchMode.touchpad);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await tester.tap(key('ws-bar-leave'));
      await settle(tester);
      expect(s.spy.calls, contains('leave'));
      expect(key('ws-bar-switch'), findsNothing);
      expect(
        find.byIcon(Icons.touch_app_outlined),
        findsOneWidget,
        reason: 'the saved mode is back',
      );
      expect(s.prefs.touchMode, TouchMode.touchpad);
      // The picture is the display again: 1920 x 1080 fits 390 wide, and a tap
      // on its middle is at the display's middle in the workspace mode.
      await openOptions(tester);
      expect(key('session-workspace-entry'), findsOneWidget);
    });

    testWidgets('the options row leaves too', (tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await openOptions(tester);
      await tester.tap(key('session-workspace-exit'));
      await settle(tester);
      expect(s.spy.calls, contains('leave'));
      expect(key('ws-bar-switch'), findsNothing);
    });

    testWidgets('back leaves the workspace first and only then asks about disconnecting', (
      tester,
    ) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(s.spy.calls, contains('leave'));
      expect(find.text('Disconnect from Office PC?'), findsNothing);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.textContaining('Disconnect'), findsWidgets);
    });

    testWidgets('after a reconnect the new workspace starts from the whole screen', (
      tester,
    ) async {
      final s = await pumpPage(tester, mode: TouchMode.touchpad);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      s.session.simulateReconnected();
      await settle(tester);
      expect(key('ws-bar-switch'), findsNothing);
      expect(find.byIcon(Icons.touch_app_outlined), findsOneWidget);
      // The new workspace can be entered again, and reports again.
      await enterWorkspace(tester);
      expect(s.session.spy!.screens, hasLength(1));
      expect(find.text('Apps and windows'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('screenshots', () {
    Future<Setup> shoot(
      WidgetTester tester, {
      SpySession? session,
      PhotoSaveOutcome outcome = PhotoSaveOutcome.saved,
    }) async {
      final s = await pumpPage(tester, session: session, photoOutcome: outcome);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      return s;
    }

    testWidgets('to the phone: a full PNG goes to the photo library', (tester) async {
      final s = await shoot(tester);
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      expect(key('ws-shot-phone'), findsOneWidget);
      expect(key('ws-shot-clipboard'), findsOneWidget);
      await tester.tap(key('ws-shot-phone'));
      await waitFor(tester, find.text('Saved to Photos'));
      expect(s.spy.calls, contains('screenshot'));
      final saved = s.photos.saved.single;
      expect(saved.png.take(4), [0x89, 0x50, 0x4e, 0x47]);
      expect(saved.name, matches(RegExp(r'^kubedesk-\d{8}-\d{6}$')));
      expect(find.text('Saved to Photos'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('to the clipboard of the computer', (tester) async {
      final s = await shoot(tester);
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      await tester.tap(key('ws-shot-clipboard'));
      await waitFor(
        tester,
        find.text('Put on the computer’s clipboard'),
        andNo: key('ws-shot-clipboard'),
      );
      expect(s.spy.calls, contains('screenshot clipboard'));
      expect(s.photos.saved, isEmpty);
      expect(find.text('Put on the computer’s clipboard'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('without the clipboard grant there is nothing to choose: it goes to the phone', (
      tester,
    ) async {
      final s = await shoot(tester);
      s.session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.clipboardWrite),
      );
      await tester.pump();
      await tester.tap(key('ws-bar-shot'));
      await waitFor(tester, find.text('Saved to Photos'));
      expect(key('ws-shot-clipboard'), findsNothing);
      expect(s.photos.saved, hasLength(1));
      expect(s.spy.calls, isNot(contains('screenshot clipboard')));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a computer without the clipboard operation offers no choice either', (
      tester,
    ) async {
      final s = await shoot(
        tester,
        session: SpySession(
          capabilities: WorkspaceCapability.values.toSet()..remove(WorkspaceCapability.clipboard),
        ),
      );
      await tester.tap(key('ws-bar-shot'));
      await waitFor(tester, find.text('Saved to Photos'));
      expect(key('ws-shot-clipboard'), findsNothing);
      expect(s.photos.saved, hasLength(1));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a computer without screenshots has no button', (tester) async {
      await shoot(
        tester,
        session: SpySession(
          capabilities: WorkspaceCapability.values.toSet()..remove(WorkspaceCapability.screenshot),
        ),
      );
      expect(key('ws-bar-shot'), findsNothing);
      expect(key('ws-bar-leave'), findsOneWidget);
    });

    testWidgets('the computer refusing its clipboard is said', (tester) async {
      await shoot(
        tester,
        session: SpySession(options: const MockOptions.test(workspaceClipboardWrite: false)),
      );
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      await tester.tap(key('ws-shot-clipboard'));
      await waitFor(tester, find.text('The computer hasn’t allowed writing to its clipboard.'));
      expect(find.text('The computer hasn’t allowed writing to its clipboard.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('no window chosen: the button waits', (tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tester.tap(key('ws-bar-shot'), warnIfMissed: false);
      await settle(tester);
      expect(s.spy.calls.where((c) => c.startsWith('screenshot')), isEmpty);
    });

    for (final (outcome, text) in [
      (PhotoSaveOutcome.noSpace, 'Not enough storage on this phone.'),
      (PhotoSaveOutcome.failed, 'Couldn’t save the screenshot.'),
    ]) {
      testWidgets('saving ends as ${outcome.name}', (tester) async {
        await shoot(tester, outcome: outcome);
        await tester.tap(key('ws-bar-shot'));
        await settle(tester);
        await tester.tap(key('ws-shot-phone'));
        await waitFor(tester, find.text(text));
        expect(find.text(text), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
      });
    }

    testWidgets('a photo permission that is refused is explained, with the way to the settings', (
      tester,
    ) async {
      await shoot(tester, outcome: PhotoSaveOutcome.denied);
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      await tester.tap(key('ws-shot-phone'));
      await waitFor(tester, find.text('Can’t save to Photos'));
      expect(find.text('Can’t save to Photos'), findsOneWidget);
      expect(find.textContaining('Open Settings, choose Apps, then KubeDesk'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(find.text('Can’t save to Photos'), findsNothing);
    });

    testWidgets('on an iPhone the explanation is the one for iOS', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await shoot(tester, outcome: PhotoSaveOutcome.denied);
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      await tester.tap(key('ws-shot-phone'));
      await waitFor(tester, find.textContaining('choose KubeDesk, then Photos'));
      expect(find.textContaining('choose KubeDesk, then Photos'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the explanation is in Chinese too', (tester) async {
      final s = await pumpPage(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        photoOutcome: PhotoSaveOutcome.denied,
      );
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await tester.tap(key('ws-bar-shot'));
      await settle(tester);
      await tester.tap(key('ws-shot-phone'));
      await waitFor(tester, find.text('无法保存到相册'));
      expect(find.text('无法保存到相册'), findsOneWidget);
      expect(find.textContaining('请打开系统「设置」'), findsOneWidget);
      expect(s.photos.saved, hasLength(1), reason: 'the attempt was made');
    });

    testWidgets('a window that is gone, a failed capture and an empty answer are said', (
      tester,
    ) async {
      final s = await shoot(tester);
      Future<void> take() async {
        await tester.tap(key('ws-bar-shot'));
        await settle(tester);
        await tester.tap(key('ws-shot-phone'));
        await tester.pump();
        await tester.pump(ms(300));
      }

      s.spy.scripted['shot'] = const WorkspaceResult(WorkspaceStatus.windowNotFound);
      await take();
      expect(find.text('Choose a window first.'), findsOneWidget);
      s.spy.scripted['shot'] = const WorkspaceResult(WorkspaceStatus.unavailable);
      await take();
      expect(
        find.text('The workspace isn’t available right now. Check the connection.'),
        findsOneWidget,
      );
      s.spy.scripted['shot'] = WorkspaceResult(WorkspaceStatus.success, png: Uint8List(0));
      await take();
      expect(find.text('Couldn’t take the screenshot.'), findsOneWidget);
      expect(s.photos.saved, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('look', () {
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
    ]) {
      testWidgets('the workspace fits: $name', (tester) async {
        await pumpPage(tester, size: size, textScale: scale, settings: settings);
        await enterWorkspace(tester);
        expect(tester.takeException(), isNull);
        await chooseWindow(tester, 12);
        expect(tester.takeException(), isNull);
        await tester.tap(key('ws-bar-shot'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(10, 10));
        await settle(tester);
        await openOptions(tester);
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 6));
      });
    }
  });
}
