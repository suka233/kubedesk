// Renders reference images of what the person at the Mac is told about the quick
// restore while the screen matches a controller's window (the last rows of the
// host settings), and of the display menu of a controller whose host app is too
// old to show several displays during a match. Each in both languages and both
// brightnesses. It only runs when KD_SHOT_DIR names a folder to write them to,
// and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS
// one).
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/settings/settings_host_security.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/onboarding/_harness.dart' show TestEnv;
import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

const _locales = [('en', Locale('en')), ('zh', Locale('zh'))];

Future<void> _settingsShot(
  WidgetTester tester, {
  required String name,
  required Brightness brightness,
  required Locale locale,
  required Size size,
}) async {
  await TestEnv.create(initial: const AppSettings(serverAddress: 'https://example.com'));
  shotSize(tester, size);
  await tester.pumpWidget(
    shotApp(
      const SingleChildScrollView(
        padding: EdgeInsets.all(24),
        child: HostSecuritySection(),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  // The rows for virtual displays are the last of the section.
  await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -4000));
  await tester.pumpAndSettle();
  await saveShot(tester, name);
}

MockRemoteSession _oldHost() => MockRemoteSession(
  options: const MockOptions.test(remoteVirtualDisplays: true, matchWindowMultiDisplay: false),
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: 'Design MacBook',
  peerPlatform: DevicePlatform.macos,
);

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
  setUpAll(loadShotFonts);

  for (final (name, locale) in _locales) {
    for (final brightness in Brightness.values) {
      final look = '$name-${brightness.name}';

      testWidgets(
        'host settings, the quick restore row ($look)',
        (tester) => _settingsShot(
          tester,
          name: 'settings-restore-$look',
          brightness: brightness,
          locale: locale,
          size: const Size(760, 560),
        ),
        skip: !canShoot,
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'host settings, the quick restore row in a narrow window ($look)',
        (tester) => _settingsShot(
          tester,
          name: 'settings-restore-narrow-$look',
          brightness: brightness,
          locale: locale,
          size: const Size(460, 640),
        ),
        skip: !canShoot,
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets('display menu of an older host while matching ($look)', (tester) async {
        final s = _oldHost();
        addTearDown(s.close);
        shotSize(tester, const Size(1100, 720));
        tester.view.display.size = const Size(3024, 1964);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          shotApp(
            WindowScope(
              controls: FakeWindowControls(),
              child: SessionPage(session: s),
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        SessionViewState.of(s).toolbarPinned = true;
        await tester.pump();
        await tester.pump();
        await _openDisplayMenu(tester);
        await tester.tap(find.byKey(const ValueKey('match-window-switch')));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        // The press closed the menu.
        await _openDisplayMenu(tester);
        // Hover the tiled entry so that the reason shows.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('display-menu-tiled'))));
        await tester.pump(const Duration(milliseconds: 700));
        await saveShot(tester, 'match-menu-old-host-$look');
      }, skip: !canShoot);
    }
  }
}
