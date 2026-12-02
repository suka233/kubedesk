import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';
import '../../support/workspace_fakes.dart';
import '../../support/workspace_page.dart';

const _noteEn =
    'This computer’s virtual display isn’t available, so windows are resized directly instead.';
const _noteZh = '这台电脑的虚拟屏不可用，已改为直接调整窗口大小';
const _resizeFailedEn = 'Can’t resize this window, so it’s shown at its original size.';

/// A session whose computer was asked for a virtual display, which fails.
SpySession fallbackSession() => SpySession(
  options: const MockOptions.test(
    workspaceVirtualDisplay: true,
    workspaceVirtualDisplayFails: true,
  ),
);

Future<void> pastTheNote(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSessionCoach();
  });

  group('the computer falls back to resizing the window', () {
    testWidgets('says so once the first window is chosen', (tester) async {
      final s = await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(s.spy.currentTarget!.captureMode, WorkspaceCaptureMode.virtualDisplayFallback);
      expect(find.text(_noteEn), findsOneWidget);
      await pastTheNote(tester);
      expect(find.text(_noteEn), findsNothing, reason: 'a light note, it goes away by itself');
    });

    testWidgets('and never again in the same session', (tester) async {
      final s = await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await pastTheNote(tester);

      // Another window of the same session.
      await tester.tap(key('ws-bar-switch'));
      await settle(tester);
      await chooseWindow(tester, 11);
      expect(s.spy.currentTarget!.captureMode, WorkspaceCaptureMode.virtualDisplayFallback);
      expect(find.text(_noteEn), findsNothing);

      // Out of the workspace and in again.
      await tester.tap(key('ws-bar-leave'));
      await settle(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(find.text(_noteEn), findsNothing);

      // A turn of the phone puts the window in its place again.
      tester.view.physicalSize = const Size(844, 390) * 3;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(_noteEn), findsNothing);
      await pastTheNote(tester);
    });

    testWidgets('not again after a reconnect, which is still the same session', (tester) async {
      final s = await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      await pastTheNote(tester);
      s.session.simulateReconnected();
      await settle(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(
        s.session.spy!.currentTarget!.captureMode,
        WorkspaceCaptureMode.virtualDisplayFallback,
      );
      expect(find.text(_noteEn), findsNothing);
    });

    testWidgets('a new session says it again', (tester) async {
      await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(find.text(_noteEn), findsOneWidget);
      await pastTheNote(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(find.text(_noteEn), findsOneWidget);
      await pastTheNote(tester);
    });

    testWidgets('also when the window arrives while the list is closed', (tester) async {
      final s = await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text(_noteEn), findsNothing);
      await s.spy.selectWindow(10);
      await settle(tester);
      expect(find.text(_noteEn), findsOneWidget);
      await pastTheNote(tester);
    });

    testWidgets('together with the note about a window that cannot be resized', (tester) async {
      await pumpPage(tester, session: fallbackSession());
      await enterWorkspace(tester);
      await chooseWindow(tester, 12);
      // One chip says both, so that neither replaces the other.
      expect(find.text('$_resizeFailedEn\n$_noteEn'), findsOneWidget);
      await pastTheNote(tester);
    });

    testWidgets('in Chinese', (tester) async {
      await pumpPage(
        tester,
        session: fallbackSession(),
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(find.text(_noteZh), findsOneWidget);
      await pastTheNote(tester);
    });

    for (final (name, size, scale, settings) in [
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
      ('320x568', const Size(320, 568), 1.0, const AppSettings(serverAddress: kTestServer)),
      ('landscape', kPhoneLandscape, 1.0, const AppSettings(serverAddress: kTestServer)),
    ]) {
      testWidgets('fits on the screen: $name', (tester) async {
        await pumpPage(
          tester,
          session: fallbackSession(),
          size: size,
          textScale: scale,
          settings: settings,
        );
        await enterWorkspace(tester);
        // The terminal window cannot be resized either: the longest note there is.
        await chooseWindow(tester, 12);
        expect(tester.takeException(), isNull);
        final chip = tester.getRect(
          find
              .ancestor(
                of: find.textContaining(
                  settings.language == LanguageSetting.zh ? '虚拟屏' : 'virtual display',
                ),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(chip.left, greaterThanOrEqualTo(0));
        expect(chip.right, lessThanOrEqualTo(size.width));
        await pastTheNote(tester);
      });
    }
  });

  group('no note when there is nothing to say', () {
    testWidgets('the virtual display works', (tester) async {
      final s = await pumpPage(
        tester,
        session: SpySession(options: const MockOptions.test(workspaceVirtualDisplay: true)),
      );
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(s.spy.currentTarget!.captureMode, WorkspaceCaptureMode.virtualDisplay);
      expect(find.text(_noteEn), findsNothing);
      expect(find.textContaining('virtual display'), findsNothing);
    });

    testWidgets('the computer was never asked for one', (tester) async {
      final s = await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 10);
      expect(s.spy.currentTarget!.captureMode, WorkspaceCaptureMode.window);
      expect(find.text(_noteEn), findsNothing);
    });

    testWidgets('a note about a window that cannot be resized comes alone', (tester) async {
      await pumpPage(tester);
      await enterWorkspace(tester);
      await chooseWindow(tester, 12);
      expect(find.text(_resizeFailedEn), findsOneWidget);
      expect(find.textContaining('virtual display'), findsNothing);
      await pastTheNote(tester);
    });
  });
}
