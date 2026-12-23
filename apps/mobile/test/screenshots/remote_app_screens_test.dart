// Renders reference images of single applications on a phone: the list of applications (from the
// desktop, while one is shown, and while somebody else has one, with and without the right to
// take over), the cover while one opens, and the session with one, upright, on its side, with the
// keyboard keys open and after a lost connection; and the toolbar with every button on narrow
// phones. It only runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_app_controller.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_app_size.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_apps_page.dart';
import 'package:kubedesk_mobile/features/session/open_session_widgets.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../features/remote_app/_support.dart';
import '../support/harness.dart';
import '../support/workspace_page.dart' show key, settle;
import '_shot_support.dart';

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
];

void main() {
  setUpAll(loadShotFonts);

  for (final (look, language, theme) in _looks) {
    Future<(AppSession, RemoteAppController)> list(
      WidgetTester tester, {
      AppSession? session,
      bool shown = false,
    }) async {
      final s = session ?? AppSession();
      addTearDown(s.close);
      final controller = RemoteAppController(s, peerId: s.peerId)
        ..viewportChanged(remoteAppSize(const Size(390, 700)));
      addTearDown(controller.dispose);
      final collab = SessionCollab.of(s);
      addTearDown(collab!.dispose);
      if (shown) await s.startAppView(1, remoteAppSize(const Size(390, 700)));
      await startMockShot(
        tester,
        asRoute((_) => RemoteAppsPage(controller: controller, collab: collab)),
        language: language,
        theme: theme,
        prepare: (_) => MobilePrefs.instance.rememberApp(s.peerId, 'app.wechat'),
      );
      await settle(tester);
      return (s, controller);
    }

    Future<AppSession> page(WidgetTester tester, {Size size = const Size(390, 844)}) async {
      skipSessionCoach();
      final s = AppSession();
      addTearDown(s.close);
      await startMockShot(
        tester,
        (_) => const OpenSessionPage(),
        language: language,
        theme: theme,
        size: size,
        prepare: (_) async => OpenSessions.instance.add(s),
      );
      await settle(tester);
      return s;
    }

    Future<void> open(WidgetTester tester) async {
      await tester.tap(key('toolbar-apps'));
      await settle(tester);
      await tester.tap(key('remote-app-1'));
      await settle(tester);
    }

    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('the list $look', (tester) async {
      await list(tester);
      await saveShot(tester, 'remote-apps-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the list while an application is shown $look', (tester) async {
      await list(tester, shown: true);
      await saveShot(tester, 'remote-apps-shown-$look');
      await tester.tap(key('remote-app-quit'));
      await settle(tester);
      await saveShot(tester, 'remote-apps-quit-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the list while somebody else has an application $look', (tester) async {
      await list(tester, session: AppSession(occupantName: 'Robin', trusted: false));
      await saveShot(tester, 'remote-apps-occupied-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('taking over $look', (tester) async {
      final (s, _) = await list(tester, session: AppSession(occupantName: 'Robin', trusted: true));
      s.room.stays = true;
      await saveShot(tester, 'remote-apps-take-over-$look');
      await tester.tap(key('remote-app-1'));
      await settle(tester);
      await saveShot(tester, 'remote-apps-take-over-confirm-$look');
      await tester.tap(key('remote-app-confirm'));
      await settle(tester);
      await saveShot(tester, 'remote-apps-taking-over-$look');
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
      await saveShot(tester, 'remote-apps-take-over-failed-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the list without a permission $look', (tester) async {
      await list(tester, session: AppSession(failureCode: 'app_view_accessibility_denied'));
      await saveShot(tester, 'remote-apps-denied-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the session $look', (tester) async {
      final s = await page(tester);
      await saveShot(tester, 'session-desktop-$look');
      s.hold = Completer();
      await open(tester);
      await saveShot(tester, 'session-opening-$look');
      s.hold!.complete();
      await settle(tester);
      await saveShot(tester, 'session-app-$look');
      await tester.tap(key('toolbar-switch'));
      await settle(tester);
      await saveShot(tester, 'session-app-switcher-$look');
      await tester.tap(find.byType(SessionThumbnail));
      await settle(tester);
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'Keychain');
      await settle(tester);
      await saveShot(tester, 'session-app-notice-$look');
      s.moveCaret(Offset(200, s.shown.height - 60));
      await tester.tap(find.byIcon(Icons.keyboard_outlined));
      tester.view.viewInsets = const FakeViewPadding(bottom: 320 * 2);
      await settle(tester);
      await saveShot(tester, 'session-app-keyboard-$look');
      await finish(tester);
    }, skip: !canShoot);

    for (final width in [360.0, 390.0]) {
      testWidgets('every button at $width points $look', (tester) async {
        await page(tester, size: Size(width, 780));
        final at = '${width.toInt()}-$look';
        await saveShot(tester, 'toolbar-$at');
        OpenSessions.instance.current!.view.setZoom(1.5);
        await settle(tester);
        await saveShot(tester, 'toolbar-zoomed-$at');
        OpenSessions.instance.current!.view.reset();
        await settle(tester);
        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await settle(tester);
        await tester.dragUntilVisible(
          key('session-switch-row'),
          find.byType(ListView).last,
          const Offset(0, -200),
        );
        await settle(tester);
        await saveShot(tester, 'toolbar-more-$at');
        await finish(tester);
      }, skip: !canShoot);
    }

    testWidgets('an application that ended in the background $look', (tester) async {
      final s = await page(tester);
      await open(tester);
      final mac = OpenSessions.instance.current!;
      final office = OpenSessions.instance.add(AppSession());
      addTearDown(office.session.close);
      await settle(tester);
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      OpenSessions.instance.show(mac);
      await settle(tester);
      await saveShot(tester, 'session-app-ended-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('an application after a lost connection $look', (tester) async {
      final s = await page(tester);
      await open(tester);
      s.simulateReopening();
      await settle(tester);
      await saveShot(tester, 'session-app-restoring-$look');
      s.simulateReopened(appViewOccupant: s.room.simulateJoin('Robin'));
      await settle(tester);
      await saveShot(tester, 'session-app-not-reopened-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the session on its side $look', (tester) async {
      await page(tester, size: kPhoneLandscape);
      await open(tester);
      await saveShot(tester, 'session-app-turned-$look');
      await finish(tester);
    }, skip: !canShoot);
  }

  testWidgets('the session on a small phone', (tester) async {
    skipSessionCoach();
    final s = AppSession();
    addTearDown(s.close);
    await startMockShot(
      tester,
      (_) => const OpenSessionPage(),
      language: LanguageSetting.zh,
      theme: ThemeSetting.light,
      size: kSmallPhone,
      prepare: (_) async => OpenSessions.instance.add(s),
    );
    await settle(tester);
    await saveShot(tester, 'session-small-light-zh');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }, skip: !canShoot);
}
