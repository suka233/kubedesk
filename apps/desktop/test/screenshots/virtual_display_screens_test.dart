// Renders reference images of adding a virtual display: the menu with the usual
// sizes and the groups, a group opened, and the dialog for a size of one's own.
// It only runs when KD_SHOT_DIR names a folder to write them to, and needs a
// system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

MockRemoteSession _mac(String name) => MockRemoteSession(
  options: const MockOptions.test(remoteVirtualDisplays: true),
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: name,
  peerPlatform: DevicePlatform.macos,
);

void main() {
  setUpAll(loadShotFonts);

  const looks = [
    ('zh-light', Brightness.light, Locale('zh'), '设计部的 MacBook'),
    ('zh-dark', Brightness.dark, Locale('zh'), '设计部的 MacBook'),
    ('en-light', Brightness.light, Locale('en'), 'Design MacBook'),
    ('en-dark', Brightness.dark, Locale('en'), 'Design MacBook'),
  ];

  for (final (look, brightness, locale, peer) in looks) {
    Future<MockRemoteSession> pump(WidgetTester tester) async {
      final s = _mac(peer);
      addTearDown(s.close);
      shotSize(tester, const Size(1400, 760));
      // The screen the person at the controls sits at, which is the first size offered.
      tester.view.display.size = const Size(3024, 1964);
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
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      return s;
    }

    testWidgets('add a virtual display $look', (tester) async {
      await pump(tester);
      await saveShot(tester, 'vdisplay-1-menu-$look');
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-group-laptop')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'vdisplay-2-laptops-$look');
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-group-portrait')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'vdisplay-3-portrait-$look');
    }, skip: !canShoot);

    testWidgets(
      'a custom virtual display $look',
      (tester) async {
        await pump(tester);
        await tester.tap(find.byKey(const ValueKey('display-add-virtual-custom')));
        await tester.pumpAndSettle();
        await saveShot(tester, 'vdisplay-4-custom-$look');
        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), '1200');
        await tester.enterText(fields.at(1), '1921');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'vdisplay-5-custom-error-$look');
        await tester.enterText(fields.at(0), '1600');
        await tester.enterText(fields.at(1), '1000');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'vdisplay-6-custom-ok-$look');
      },
      skip: !canShoot,
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }
}
