import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_screenshot.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import 'harness.dart';
import 'workspace_fakes.dart';

/// Helpers for tests that drive the session page through the window workspace.

Duration ms(int v) => Duration(milliseconds: v);

Finder key(String k) => find.byKey(ValueKey(k));

/// Lets the page, the sheets and the routes finish what they were doing.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(ms(100));
  }
}

class Setup {
  Setup(this.session, this.photos, this.prefs);

  final SpySession session;
  final FakePhotos photos;
  final MobilePrefs prefs;

  SpyWorkspace get spy => session.spy!;
}

Future<Setup> pumpPage(
  WidgetTester tester, {
  SpySession? session,
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  PhotoSaveOutcome photoOutcome = PhotoSaveOutcome.saved,
}) async {
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  final photos = FakePhotos(photoOutcome);
  final old = WorkspacePhotos.saver;
  WorkspacePhotos.saver = photos;
  addTearDown(() => WorkspacePhotos.saver = old);
  final spy = session ?? SpySession();
  await pumpMobileApp(
    tester,
    SessionPage(session: spy),
    size: size,
    textScale: textScale,
    prefs: prefs,
    settings: settings,
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(ms(300));
  }
  return Setup(spy, photos, prefs);
}

Future<void> openOptions(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_horiz_rounded));
  await settle(tester);
}

/// Starts the workspace from the options sheet; the list of windows opens.
Future<void> enterWorkspace(WidgetTester tester) async {
  await openOptions(tester);
  // On a small phone the row is further down the sheet.
  await tester.scrollUntilVisible(
    key('session-workspace-entry'),
    120,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.pump(ms(100));
  await tester.ensureVisible(key('session-workspace-entry'));
  await tester.pump(ms(100));
  await tester.tap(key('session-workspace-entry'));
  await settle(tester);
}

/// Chooses a window on the page of apps and windows.
Future<void> chooseWindow(WidgetTester tester, int id) async {
  await tester.scrollUntilVisible(
    key('ws-window-$id'),
    80,
    scrollable: find.descendant(
      of: find.byType(RefreshIndicator),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.ensureVisible(key('ws-window-$id'));
  await tester.pump(ms(100));
  await tester.tap(key('ws-window-$id'));
  await settle(tester);
}

/// Waits, in real time, for [finder] to show: some answers (the PNG of a
/// screenshot) are made by the engine and arrive when they are ready.
Future<void> waitFor(WidgetTester tester, Finder finder, {Finder? andNo}) async {
  bool waiting() => finder.evaluate().isEmpty || (andNo?.evaluate().isNotEmpty ?? false);
  for (var i = 0; i < 200 && waiting(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(ms(25));
  }
  await settle(tester);
}

/// Everything the other computer received since the last call.
List<String> inputs(SpySession s) => s.debugInputLog.where((l) => l != 'release-all').toList();
